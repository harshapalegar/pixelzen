# dmgbuild settings for Zen's DMG: release.sh runs
#   dmgbuild -s assets/dmg/settings.py -D app=build/PixelZen.app -D background=assets/dmg/background.tiff \
#     Zen build/Zen-x.y.z.dmg
# The window shows Zen and an Applications link on background.tiff (made by render-background.sh), with
# nothing else in the way: no toolbar, sidebar, path or status bar.
import os.path

app = defines["app"]  # noqa: F821 (provided by dmgbuild)

format = "UDZO"
filesystem = "HFS+"
files = [app]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(app, "Contents", "Resources", "zen.icns")  # the disk's own icon

background = defines["background"]  # noqa: F821
window_rect = ((200, 120), (900, 550))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
show_icon_preview = False
include_icon_view_settings = True

arrange_by = None
grid_spacing = 100
label_pos = "bottom"
icon_size = 144
text_size = 13
# Where background.html leaves room (board 12: Zen's icon on the left, Applications on the right).
icon_locations = {
    os.path.basename(app): (250, 258),
    "Applications": (659, 258),
}
