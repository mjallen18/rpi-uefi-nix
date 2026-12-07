/* Test fixture for acpi_check.py: one of each thing the checker reads. */
DefinitionBlock ("", "DSDT", 2, "RPIUEF", "FIXTURE", 1)
{
  Name (WOSF, 0)

  Scope (\_SB)
  {
    Device (RP1B)
    {
      Name (_HID, "ACPI0004")
      Name (_UID, 0)

      Device (DMA0) { Name (_HID, "RPI0004") Name (_UID, 0) }

      Device (ETH0)
      {
        Name (_HID, "RPI0001")
        Name (_CID, "PRP0001")
        Name (_UID, 0)
        Name (_DSD, Package () {
          ToUUID ("daffd814-6eba-4d8c-8a91-bc9bbf4aa301"),
          Package () {
            Package () { "compatible", "raspberrypi,rp1-gem" },
            Package () { "phy-mode", "rgmii-id" },
            Package () { "bank-widths", Package () { 32, 22 } },
            Package () { "reset-gpios", Package () { ^ETH0, 0, 0, 1 } },
            Package () { "local-mac-address", Buffer (6) { 0x89, 0x67, 0x45, 0x23, 0x01, 0xEF } },
          }
        })
      }
    }

    Device (CPUF)
    {
      Name (_HID, "PRP0001")
      Name (_UID, 5)
      Name (_CRS, ResourceTemplate () {
        Memory32Fixed (ReadWrite, 0x7D200000, 0x00000308)
      })
      Method (_STA, 0, NotSerialized)
      {
        If (\WOSF) { Return (0) }
        Return (0xF)
      }
    }

    /* Same name as RP1B.DMA0: "DMA0" must mean this one, not be ambiguous. */
    Device (DMA0) { Name (_HID, "RPI1010") Name (_UID, 0) }

    /* Two devices sharing (_HID, _UID), for the uniqueness assertion. */
    Device (DUP1) { Name (_HID, "RPI1012") Name (_UID, 0) }
    Device (DUP2) { Name (_HID, "RPI1012") Name (_UID, 0) }
  }
}
