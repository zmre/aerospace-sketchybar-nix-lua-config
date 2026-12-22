require("sbar-config-libs/items.apple")
require("sbar-config-libs/items.menus")
-- sketchybarrc-rift (the Rift trial) sets the global wm = "rift"; the stock
-- sketchybarrc leaves it unset and keeps the AeroSpace widget.
if wm == "rift" then
  require("sbar-config-libs/items.rifts")
else
  require("sbar-config-libs/items.aerospaces")
end
require("sbar-config-libs/items.front_app")
require("sbar-config-libs/items.calendar")
require("sbar-config-libs/items.widgets")
-- Commenting out for now until https://github.com/FelixKratz/SketchyBar/issues/708 is resolved
--require("sbar-config-libs/items.media")
