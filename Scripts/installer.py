"""Finder layout in points. Executed by dmgbuild in a clean staging directory."""
files = [defines["app"]]
format = "UDZO"
filesystem = "HFS+"
symlinks = {"Applications": "/Applications"}
window_rect = ((180, 160), (620, 362))
icon_locations = {"Dot Connect.app": (158, 186), "Applications": (462, 186)}
icon_size = 108
text_size = 13
background = defines["background"]
icon = defines["app"] + "/Contents/Resources/DotConnect.icns"
