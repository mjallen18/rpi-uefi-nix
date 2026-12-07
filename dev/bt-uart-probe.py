#!/usr/bin/env python3
"""Talk HCI to the Pi 5's Bluetooth UART from Linux on an ACPI boot.

Toggling BT_ON can take the Wi-Fi side of the shared chip down; if wlan0
disappears afterwards, cycle WL_ON (GIO0 pin 28) with the SDIO host
unbound and reload brcmfmac.

    sudo python3 -I bt-uart-probe.py

Proves that the pins, BT_ON and the UART clock reach the CYW43455's
Bluetooth side before any driver work: routes GPIO24-27 to UART0 (D0
function numbers), drives BT_ON (GPIO29) high, programs the BCM2712 BT
UART (a 16550, registers 32-bit with shift 2, 96 MHz clock) for 115200 8N1
with RTS asserted, and sends HCI_Reset, Read_Local_Version and
Read_BD_ADDR, printing each event in hex. Everything it changes is put
back on exit.

The UART is driven through /dev/mem rather than a spare ttyS port: a
runtime 8250 port cannot be pointed at new MMIO from userspace without
UPF_IOREMAP, which TIOCSSERIAL does not let userspace set, and the port
would oops on its NULL membase. Nothing in Linux claims these three
register blocks on an ACPI boot, so STRICT_DEVMEM allows the mappings.
D0 boards only (GIO0._HRV, the firmware's SREV, reads 1 on D0).
"""

import ctypes
import mmap
import os
import struct
import sys
import time

PINCTRL = 0x107D504100
GIO = 0x107D508500
UART = 0x107D50C000
UART_CLK = 96_000_000
BAUD = 115200
BT_ON = 29
UART0_FUNC_D0 = 4
# GPIO24..27 (RTS, CTS, TXD, RXD): mux shift in PINCTRL+0x08, pull shift in
# PINCTRL+0x14, pull as the devicetree sets it (0 none, 2 up).
PINS = ((24, 0, 12, 0), (25, 4, 14, 2), (26, 8, 16, 0), (27, 12, 18, 2))
HRV = "/sys/bus/acpi/devices/RPI1020:00/hrv"
D0_SREV = 1
# How long the chip may take to boot after BT_ON.
SETTLE = 1.0

# 16550 registers (index << 2)
RBR = THR = DLL = 0x00
IER = DLM = 0x04
FCR = 0x08
LCR = 0x0C
MCR = 0x10
LSR = 0x14
LSR_DR, LSR_THRE = 0x01, 0x20

COMMANDS = (
    ("HCI_Reset", bytes.fromhex("01030c00")),
    ("Read_Local_Version", bytes.fromhex("01011000")),
    ("Read_BD_ADDR", bytes.fromhex("01091000")),
)


class Regs:
    """32-bit registers of one MMIO block, through a /dev/mem mapping."""

    def __init__(self, fd, base):
        page = base & ~(mmap.PAGESIZE - 1)
        self.off = base - page
        self.map = mmap.mmap(fd, mmap.PAGESIZE, mmap.MAP_SHARED,
                             mmap.PROT_READ | mmap.PROT_WRITE, offset=page)

    # One 32-bit load or store per access: struct.pack_into/unpack_from on
    # an mmap copy byte by byte, and this UART takes every byte-lane write
    # to THR as a character (and a byte read of RBR pops the FIFO).
    def reg(self, reg):
        return ctypes.c_uint32.from_buffer(self.map, self.off + reg)

    def rd(self, reg):
        return self.reg(reg).value

    def wr(self, reg, val):
        self.reg(reg).value = val & 0xFFFFFFFF

    def field(self, reg, shift, width, val):
        mask = ((1 << width) - 1) << shift
        self.wr(reg, (self.rd(reg) & ~mask) | (val << shift))


def read_event(uart, timeout=1.0):
    """One HCI event (04 code len params...), or what arrived before timeout."""
    buf = bytearray()
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if uart.rd(LSR) & LSR_DR:
            buf.append(uart.rd(RBR) & 0xFF)
            if len(buf) >= 3 and len(buf) == 3 + buf[2]:
                break
        else:
            time.sleep(0.0005)
    return bytes(buf)


def send(uart, data):
    for b in data:
        deadline = time.monotonic() + 1.0
        while not uart.rd(LSR) & LSR_THRE:
            if time.monotonic() > deadline:
                raise TimeoutError("transmitter stuck (CTS never asserted?)")
        uart.wr(THR, b)


def main():
    if os.geteuid() != 0:
        sys.exit("must run as root (/dev/mem)")
    try:
        with open(HRV) as f:
            srev = int(f.read().strip())
    except OSError as e:
        sys.exit(f"cannot read {HRV}: {e}")
    if srev != D0_SREV:
        sys.exit(f"SREV {srev}: this probe only knows the D0 pin functions")

    fd = os.open("/dev/mem", os.O_RDWR | os.O_SYNC)
    pinctrl, gio, uart = Regs(fd, PINCTRL), Regs(fd, GIO), Regs(fd, UART)
    saved_pins = (pinctrl.rd(0x08), pinctrl.rd(0x14))
    saved_gio = (gio.rd(0x04), gio.rd(0x08))
    saved_uart = {r: uart.rd(r) for r in (IER, LCR, MCR)}
    try:
        print(f"before: mux=0x{saved_pins[0]:08x} pull=0x{saved_pins[1]:08x} "
              f"BT_ON dir={'in' if saved_gio[1] >> BT_ON & 1 else 'out'} "
              f"level={saved_gio[0] >> BT_ON & 1}")
        for _, mshift, pshift, pull in PINS:
            pinctrl.field(0x08, mshift, 4, UART0_FUNC_D0)
            pinctrl.field(0x14, pshift, 2, pull)
        # RTS must be deasserted while BT_ON rises: a CYW43455 powered up
        # with RTS asserted boots into autobaud mode, where its ROM answers
        # only HCI_Reset and the patch-download commands (hci_bcm's
        # drive_rts_on_open does the same). BT_ON low first so the chip sees
        # a clean power-up, then high.
        uart.wr(MCR, 0)
        gio.field(0x04, BT_ON, 1, 0)
        gio.field(0x08, BT_ON, 1, 0)
        time.sleep(0.05)
        gio.field(0x04, BT_ON, 1, 1)
        time.sleep(0.05)  # chip samples RTS while it powers up
        print(f"after:  mux=0x{pinctrl.rd(0x08):08x} pull=0x{pinctrl.rd(0x14):08x} "
              f"BT_ON level={gio.rd(0x04) >> BT_ON & 1}")

        div = round(UART_CLK / (16 * BAUD))
        uart.wr(IER, 0)
        uart.wr(LCR, 0x80)
        uart.wr(DLL, div & 0xFF)
        uart.wr(DLM, div >> 8)
        uart.wr(LCR, 0x03)
        uart.wr(FCR, 0x07)
        uart.wr(MCR, 0x02)  # RTS asserted: the chip may send
        # The chip boots for a while after BT_ON and may announce itself
        # (a Command Complete for opcode 0); show it, then start clean.
        boot = read_event(uart, timeout=SETTLE)
        time.sleep(0.05)
        while uart.rd(LSR) & LSR_DR:
            boot += bytes([uart.rd(RBR) & 0xFF])
        print(f"after BT_ON: {boot.hex(' ') or '(nothing)'}")
        print(f"uart: divisor {div} ({UART_CLK / (16 * div):.0f} baud), "
              f"LSR=0x{uart.rd(LSR):02x}")

        ok = True
        for name, cmd in COMMANDS:
            send(uart, cmd)
            ev = read_event(uart)
            print(f"{name}: {ev.hex(' ') or '(no reply)'}")
            ok = ok and len(ev) >= 7 and ev[0] == 0x04 and ev[1] == 0x0E and ev[6] == 0
            if name == "Read_Local_Version" and len(ev) == 15:
                hci_ver, hci_rev, lmp_ver, manuf, lmp_sub = struct.unpack_from("<BHBHH", ev, 7)
                print(f"  HCI {hci_ver} rev 0x{hci_rev:04x}, LMP {lmp_ver} "
                      f"subversion 0x{lmp_sub:04x}, manufacturer {manuf}")
            if name == "Read_BD_ADDR" and len(ev) == 13:
                print("  BD_ADDR " + ":".join(f"{b:02x}" for b in reversed(ev[7:13])))
        return 0 if ok else 1
    finally:
        uart.wr(MCR, saved_uart[MCR])
        uart.wr(LCR, saved_uart[LCR])
        uart.wr(IER, saved_uart[IER])
        gio.wr(0x04, saved_gio[0])
        gio.wr(0x08, saved_gio[1])
        pinctrl.wr(0x08, saved_pins[0])
        pinctrl.wr(0x14, saved_pins[1])
        os.close(fd)


if __name__ == "__main__":
    sys.exit(main())
