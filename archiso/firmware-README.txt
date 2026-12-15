Xiaomi Book S 12.4 (SC8180X) - Vendor Firmware Drop-in Directory
================================================================

This Live image ships WITHOUT proprietary Qualcomm/Xiaomi firmware blobs.
After writing the image to a USB drive with `dd`, copy the firmware files
extracted from your Xiaomi Book S 12.4 Windows installation into this
`firmware/` directory on the `MIBOOK_EFI` FAT32 partition.

Two layouts are both supported automatically on boot:

Option 1 (Structured layout):
  firmware/qcom/XIAOMI/BOOK124/
    qcdxkmsuc8180.mbn   (GPU ZAP shader)
    qcadsp8180.mbn      (ADSP)
    qccdsp8180.mbn      (CDSP)
    qcslpi8180.mbn      (SLPI)
    qcmpss8180_nm.mbn   (MPSS, no-modem)
    qcvss8180.mbn       (VPU / Venus)
    wlanmdsp.mbn        (Wi-Fi DSP)
    qdsp6m.qdb          (DSP database)
    adspr.jsn adspua.jsn cdspr.jsn charger.jsn modemr.jsn modemuw.jsn
  firmware/qcom/sc8180x/
    venus.mbn venus-noreloc.mbn
  firmware/qcom/
    a680_sqe.fw a680_gmu.bin

Option 2 (Flat layout):
  Simply drop all the files above directly into `firmware/` — the initramfs
  hook will automatically sort them into the right paths in RAM on boot.

If you boot without placing firmware here first, the Live system still boots
into a CLI shell; you can mount your Windows partition and run:
  mibook-load-firmware /mnt/win
