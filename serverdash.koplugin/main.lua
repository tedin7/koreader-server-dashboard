local Dispatcher = require("dispatcher")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local ServerDash = WidgetContainer:extend{
    name = "serverdash",
    is_doc_only = false,
}

function ServerDash:init()
    Dispatcher:registerAction("serverdash_open", {
        category = "none", event = "ServerDashOpen", title = _("Server dashboard"), general = true,
    })
    self.ui.menu:registerToMainMenu(self)
end

function ServerDash:addToMainMenu(menu_items)
    menu_items.serverdash = {
        text = _("Server dashboard"),
        sorting_hint = "tools",
        callback = function() self:open() end,
    }
end

-- on_close (optional) runs after the dashboard is closed: a custom launcher can use it to come back
function ServerDash:open(on_close)
    UIManager:show(require("serverdash_screen"):new{
        on_close = on_close, autodim = self.ui.autodim, autosuspend = self.ui.autosuspend,
    })
end

function ServerDash:onServerDashOpen()
    self:open()
    return true
end

return ServerDash
