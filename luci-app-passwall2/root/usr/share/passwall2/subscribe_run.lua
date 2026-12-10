local api = require "luci.passwall2.api"
local subscribe = require "luci.passwall2.util_subscribe"

local mode = arg[1]
local result = nil
if mode == "add" then
	result = subscribe.add(arg[2] or "")
elseif mode == "update" then
	result = subscribe.update_one(arg[2] or "", true)
elseif mode == "update_all" then
	result = subscribe.update_all()
elseif mode == "delete" then
	result = subscribe.delete(arg[2] or "")
elseif mode == "reassign" then
	result = subscribe.reassign_group(arg[2] or "", arg[3] or "")
else
	result = { status = "error", message = "Unknown operation." }
end
print(api.jsonc.stringify(result))
