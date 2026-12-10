local api = require "luci.passwall2.api"
local appname = api.appname

m = Map(appname)

local has_section = false
api.uci:foreach(appname, "global_subscribe", function(t)
	has_section = true
end)
if not has_section then
	api.uci:add(appname, "global_subscribe")
	api.uci_save(api.uci, appname, true, false)
end

function m.on_after_save(self)
	luci.sys.call("/usr/share/passwall2/subscribe_auto.sh sync >/dev/null 2>&1")
end

api.set_apply_on_parse(m)

m:append(Template(appname .. "/node_subscribe/node_subscribe"))

s = m:section(TypedSection, "global_subscribe", translate("Automatic Subscription Update"))
s.anonymous = true
s.addremove = false

o = s:option(Flag, "auto_update_enabled", translate("Enable Automatic Update"),
	translate("Automatically update all subscriptions at the configured interval."))
o.default = 0
o.rmempty = false

o = s:option(Value, "auto_update_interval", translate("Update Interval (Hours)"),
	translate("Elapsed hours between automatic updates. The next update is calculated from the last automatic update attempt."))
o.default = "24"
o.datatype = "uinteger"
o.rmempty = false
o.validate = function(self, value)
	local hours = tonumber(value)
	if not hours or hours < 1 or hours > 720 then
		return nil, translate("Update interval must be between 1 and 720 hours.")
	end
	return tostring(hours)
end

return m
