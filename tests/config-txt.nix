# Module configuration for the config-txt golden check: one of every kind of
# value the renderer handles, in more than one section.
{
  hardware.rpi-uefi = {
    enable = true;
    model = "5";
    configTxt = {
      all = {
        enable_uart = true;
        gpu_mem = 16;
        # Overrides a module default.
        device_tree_end = "0x500000";
      };
      pi4.arm_boost = false;
      pi5.usb_max_current_enable = true;
    };
    dtParams = {
      pciex1_gen = 3;
      i2c = "on";
    };
    dtOverlays = [
      "disable-bt-pi5"
      "dwc2,dr_mode=host"
    ];
    extraConfig = ''
      [cm5]
      dtoverlay=dwc2
    '';
  };
}
