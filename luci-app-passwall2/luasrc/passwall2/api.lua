module("luci.passwall2.api", package.seeall)
appname = "passwall2"
local com = require "luci.passwall2.com"
bin = require "nixio".bin
fs = require "nixio.fs"
sys = require "luci.sys"
uci = require"luci.model.uci".cursor()
util = require "luci.util"
datatypes = require "luci.cbi.datatypes"
jsonc = require "luci.jsonc"
i18n = require "luci.i18n"

LOG_FILE = "/tmp/log/passwall2.log"
CACHE_PATH = "/tmp/etc/passwall2_tmp"
TMP_PATH = "/tmp/etc/" .. appname
TMP_IFACE_PATH = TMP_PATH .. "/iface"

NEW_PORT = nil

local lang = uci:get("luci", "main", "lang") or "auto"
if lang == "auto" then
	local auto_lang = uci:get(appname, "@global[0]", "auto_lang")
	if auto_lang then lang = auto_lang end
end
if lang == "auto" then
	lang = i18n.default
end
i18n.setlanguage(lang)

function echolog(...)
	local result = table.concat({...}, " ")
	local f, err = io.open(LOG_FILE, "a")
	if f and err == nil then
		f:write(result .. "\n")
		f:close()
	end
end

function echolog_date(...)
	local result = os.date("%Y-%m-%d %H:%M:%S: ") .. table.concat({...}, " ")
	echolog(result)
end

function log(level, ...)
	local indent = ""
	if level >= 1 then
		for i = 1, level, 1 do
			indent = indent .. "  "
		end
		echolog_date(indent .. "- " .. table.concat({...}, " "))
	else
		echolog_date(table.concat({...}, " "))
	end
end

function is_old_uci()
	return sys.call("grep -E 'require[ \t]*\"uci\"' /usr/lib/lua/luci/model/uci.lua >/dev/null 2>&1") == 0
end

function uci_save(cursor, config, commit, apply)
	if is_old_uci() then
		cursor:save(config)
		if commit then
			cursor:commit(config)
			if apply then
				sys.call("/etc/init.d/" .. util.shellquote(config) .. " reload > /dev/null 2>&1 &")
			end
		end
	else
		commit = true
		if commit then
			if apply then
				cursor:commit(config)
			else
				sh_uci_commit(config)
			end
		end
	end
end

function sh_uci_set(config, section, option, val, commit)
	exec_call("uci -q set " .. util.shellquote(string.format("%s.%s.%s=%s", config, section, option, val)))
	if commit then sh_uci_commit(config) end
end

function sh_uci_del(config, section, option, commit)
	exec_call("uci -q delete " .. util.shellquote(string.format("%s.%s.%s", config, section, option)))
	if commit then sh_uci_commit(config) end
end

function sh_uci_commit(config)
	exec_call("uci -q commit " .. util.shellquote(config))
end

function set_cache_var(key, val)
	sys.call(". /usr/share/passwall2/utils.sh ; set_cache_var " .. util.shellquote(key) .. " " .. util.shellquote(val))
end

function get_cache_var(key)
	local val = sys.exec(". /usr/share/passwall2/utils.sh ; echo -n $(get_cache_var " .. util.shellquote(key) .. ")")
	if val == "" then val = nil end
	return val
end

function get_new_port()
	local cmd_format = ". /usr/share/passwall2/utils.sh ; echo -n $(get_new_port %s tcp,udp)"
	local set_port = 0
	if NEW_PORT and tonumber(NEW_PORT) then
		set_port = tonumber(NEW_PORT) + 1
	end
	NEW_PORT = tonumber(sys.exec(string.format(cmd_format, set_port == 0 and "auto" or set_port)))
	return NEW_PORT
end

function exec_call(cmd)
	local process = io.popen(cmd .. '; echo -e "\n$?"')
	local lines = {}
	local result = ""
	local return_code
	for line in process:lines() do
		lines[#lines + 1] = line
	end
	process:close()
	if #lines > 0 then
		return_code = lines[#lines]
		for i = 1, #lines - 1 do
			result = result .. lines[i] .. ((i == #lines - 1) and "" or "\n")
		end
	end
	return tonumber(return_code), trim(result)
end

function base64Decode(text)
	if not text then return '' end
	local encoded = text:gsub("%z", ""):gsub("%c", ""):gsub("_", "/"):gsub("-", "+")
	local mod4 = #encoded % 4
	encoded = encoded .. string.sub('====', mod4 + 1)
	local result = nixio.bin.b64decode(encoded)
	if result then
		return result:gsub("%z", "")
	else
		return text
	end
end

function base64Encode(text)
	local result = nixio.bin.b64encode(text)
	return result
end


function url(...)
	local url = string.format("admin/services/%s", appname)
	local args = { ... }
	for i, v in pairs(args) do
		if v ~= "" then
			url = url .. "/" .. v
		end
	end
	return require "luci.dispatcher".build_url(url)
end

function json_script(val)
	local str = jsonc.stringify(val) or "null"
	str = str:gsub("<", "\\u003c"):gsub(">", "\\u003e"):gsub("&", "\\u0026")
	str = str:gsub("\226\128\168", "\\u2028"):gsub("\226\128\169", "\\u2029")
	return str
end

function is_safe_id(val)
	return type(val) == "string" and val ~= "" and val:match("^[%w_%-%.]+$") ~= nil and not val:find("%.%.")
end

function trim(s)
	if type(s) ~= "string" then return "" end
	local i, j = 1, #s
	while i <= j and s:byte(i) <= 32 do i = i + 1 end
	while j >= i and s:byte(j) <= 32 do j = j - 1 end
	if i > j then return "" end
	return s:sub(i, j)
end

function split(full, sep)
	if full then
		full = full:gsub("%z", "")
		local off, result = 1, {}
		while true do
			local nStart, nEnd = full:find(sep, off)
			if not nEnd then
				local res = string.sub(full, off, string.len(full))
				if #res > 0 then
					table.insert(result, res)
				end
				break
			else
				table.insert(result, string.sub(full, off, nStart - 1))
				off = nEnd + 1
			end
		end
		return result
	end
	return {}
end

function repeat_exist(table, value)
	local count = 0
	for index, k in ipairs(table) do
		if k:find("-") and k == value then
			count = count + 1
		end
	end
	if count > 1 then
		return true
	end
	return false
end

function remove(...)
	for index, value in ipairs({...}) do
		if value and #value > 0 and value ~= "/" then
			sys.call("rm -rf " .. util.shellquote(value))
		end
	end
end

function get_args(arg)
	local var = {}
	for i, arg_k in pairs(arg) do
		if i > 0 then
			local v = arg[i + 1]
			if v then
				if repeat_exist(arg, v) == false then
					var[arg_k] = v
				end
			end
		end
	end
	return var
end

function is_normal_node(e)
	if e and e.type and e.protocol and (e.protocol == "_balancing" or e.protocol == "_shunt" or e.protocol == "_iface" or e.protocol == "_urltest") then
		return false
	end
	return true
end

function is_ip(val)
	local str = val:match("%[(.-)%]") or val
	return datatypes.ipaddr(str) or false
end

function is_valid_host(val)
	if type(val) ~= "string" or #val > 255 then return false end
	local host = val:match("^%[(.*)%]$") or val
	if not host:match("^[%w%.%-_:]+$") then return false end
	return (datatypes.hostname(host) or datatypes.ipaddr(host)) and true or false
end

function is_ipv6(val)
	local str = val:match("%[(.-)%]") or val
	return datatypes.ip6addr(str) or false
end

function is_ipv6addrport(val)
	local address, port = val:match("%[(.-)%]:([0-9]+)$")
	if address and datatypes.ip6addr(address) and datatypes.port(port) then
		return true
	end
	return false
end

function get_ipv6_only(val)
	local result = ""
	local inner = val:match("%[(.-)%]") or val
	if datatypes.ip6addr(inner) then
		result = inner
	end
	return result
end

function get_ipv6_full(val)
	local result = ""
	if is_ipv6(val) then
		result = val
		if not val:match("%[.-%]") then
			result = "[" .. result .. "]"
		end
	end
	return result
end

function get_ip_type(val)
	if is_ipv6(val) then
		return "6"
	elseif datatypes.ip4addr(val) then
		return "4"
	end
	return ""
end

function is_mac(val)
	return datatypes.macaddr(val)
end

function ip_or_mac(val)
	if val then
		if get_ip_type(val) == "4" then
			return "ip"
		end
		if is_mac(val) then
			return "mac"
		end
	end
	return ""
end

function iprange(val)
	if val then
		local ipStart, ipEnd = val:match("^([^/]+)-([^/]+)$")
		if (ipStart and datatypes.ip4addr(ipStart)) and (ipEnd and datatypes.ip4addr(ipEnd)) then
			return true
		end
	end
	return false
end

function get_domain_from_url(url)
	local domain = string.match(url, "//([^/]+)")
	if domain then
		return domain
	end
	return url
end

function get_node_name(node_id)
	local e
	if type(node_id) == "table" then
		e = node_id
	else
		e = uci:get_all(appname, node_id)
	end
	if e then
		if e.type and e.remarks then
			if e.protocol and (e.protocol == "_balancing" or e.protocol == "_shunt" or e.protocol == "_iface" or e.protocol == "_urltest") then
				return "%s：[%s] " % {e.type .. " " .. i18n.translatef(e.protocol), e.remarks}
			end
		end
	end
	return ""
end

local PROTOCOL_LABELS = {
	vmess = "VMess",
	vless = "VLESS",
	shadowsocks = "SS",
	wireguard = "WG",
	hysteria2 = "HY2",
	hysteria = "HY",
	tuic = "TUIC",
	anytls = "AnyTLS",
	ssh = "SSH",
	naive = "Naive",
	snell = "Snell",
	masque = "MASQUE",
	shadowsocksr = "SSR"
}

local function protocol_label(protocol)
	return PROTOCOL_LABELS[protocol] or protocol:gsub("^%l", string.upper)
end

local valid_nodes_cache = nil

function get_valid_nodes()
	if valid_nodes_cache then
		return valid_nodes_cache
	end
	local show_node_info = uci_get_type("global_other", "show_node_info") or "0"
	local nodes = {}
	local default_nodes = {}
	local other_nodes = {}
	uci:foreach(appname, "nodes", function(e)
		e.id = e[".name"]
		if e.type and e.remarks then
			if e.protocol and (e.protocol == "_balancing" or e.protocol == "_shunt" or e.protocol == "_iface" or e.protocol == "_urltest") then
				e["remark"] = "%s：[%s] " % {e.type .. " " .. i18n.translatef(e.protocol), e.remarks}
				e["node_type"] = "special"
				if not e.group or e.group == "" then
					default_nodes[#default_nodes + 1] = e
				else
					other_nodes[#other_nodes + 1] = e
				end
			end
			local port = e.port or e.hysteria2_hop or e.hysteria_hop
			if port and e.address then
				local address = e.address
				if is_ip(address) or datatypes.hostname(address) then
					local type = e.type
					if (type == "Xray" or type == "sing-box") and e.protocol then
						type = type .. " " .. protocol_label(e.protocol)
					end
					if is_ipv6(address) then address = get_ipv6_full(address) end
					e["remark"] = "%s：[%s]" % {type, e.remarks}
					if show_node_info == "1" then
						port = port:gsub(":", "-")
						e["remark"] = "%s：[%s] %s:%s" % {type, e.remarks, address, port}
					end
					e.node_type = "normal"
					if not e.group or e.group == "" then
						default_nodes[#default_nodes + 1] = e
					else
						other_nodes[#other_nodes + 1] = e
					end
				end
			end
		end
	end)
	for i = 1, #default_nodes do nodes[#nodes + 1] = default_nodes[i] end
	for i = 1, #other_nodes do nodes[#nodes + 1] = other_nodes[i] end
	valid_nodes_cache = nodes
	return nodes
end

function get_node_remarks(n)
	local remarks = ""
	if n then
		if n.protocol and (n.protocol == "_balancing" or n.protocol == "_shunt" or n.protocol == "_iface" or n.protocol == "_urltest") then
			remarks = "%s：[%s] " % {n.type .. " " .. i18n.translatef(n.protocol), n.remarks}
		else
			local type2 = n.type
			if (n.type == "Xray" or n.type == "sing-box") and n.protocol then
				type2 = type2 .. " " .. protocol_label(n.protocol)
			end
			remarks = "%s：[%s]" % {type2, n.remarks}
		end
	end
	return remarks
end

function gen_short_uuid()
	return sys.exec("echo -n $(head /dev/urandom | tr -dc A-Za-z0-9 | head -c 8)")
end

function uci_get_type(type, config, default)
	local value = uci:get_first(appname, type, config, default) or sys.exec("echo -n $(uci -q get " .. util.shellquote(string.format("%s.@%s[0].%s", appname, type, config)) .. ")")
	if (value == nil or value == "") and (default and default ~= "") then
		value = default
	end
	return value
end

function chmod_755(file)
	if file and file ~= "" then
		if not fs.access(file, "rwx", "rx", "rx") then
			fs.chmod(file, 755)
		end
	end
end

function finded_com(e)
	local bin = get_app_path(e)
	if not bin then return end
	local s = luci.sys.exec("echo -n $(type -t -p " .. util.shellquote(bin) .. " | head -n1)")
	if s == "" then
		s = nil
	end
	return s
end

function clone(org)
	local function copy(org, res)
		for k,v in pairs(org) do
			if type(v) ~= "table" then
				res[k] = v;
			else
				res[k] = {};
				copy(v, res[k])
			end
		end
	end

	local res = {}
	copy(org, res)
	return res
end

local bin_version_mem_cache = {}

local function get_bin_version_cache(file, cmd)
	if not file then return "" end
	local mem_key = file .. "\1" .. (cmd or "")
	if bin_version_mem_cache[mem_key] then
		return bin_version_mem_cache[mem_key]
	end
	sys.call("mkdir -p /tmp/etc/passwall2_tmp")
	if fs.access(file) then
		chmod_755(file)
		local q_file = util.shellquote(file)
		local md5 = sys.exec("echo -n $(md5sum " .. q_file .. " | awk '{print $1}')")
		local cache_file = "/tmp/etc/passwall2_tmp/" .. md5
		if md5 ~= "" and fs.access(cache_file) then
			local version = sys.exec("echo -n $(cat " .. util.shellquote(cache_file) .. ")")
			bin_version_mem_cache[mem_key] = version
			return version
		else
			local version = sys.exec("echo -n $(" .. q_file .. " " .. cmd .. ")")
			if version and version ~= "" then
				if md5 ~= "" then
					sys.call("echo " .. util.shellquote(version) .. " > " .. util.shellquote(cache_file))
				end
				bin_version_mem_cache[mem_key] = version
				return version
			end
		end
	end
	return ""
end

function get_app_path(app_name)
	if com[app_name] then
		local def_path = com[app_name].default_path
		local path = uci_get_type("global_app", app_name:gsub("%-","_") .. "_file")
		path = path and (#path>0 and path or def_path) or def_path
		return path
	end
end

function get_app_version(app_name, file)
	if file == nil then file = get_app_path(app_name) end
	return get_bin_version_cache(file, com[app_name].cmd_version)
end

function compare_versions(ver1, comp, ver2)
	local table = table

	if not ver1 then ver1 = "" end
	if not ver2 then ver2 = "" end

	local av1 = util.split(ver1, "[%.%-]", nil, true)
	local av2 = util.split(ver2, "[%.%-]", nil, true)

	local max = table.getn(av1)
	local n2 = table.getn(av2)
	if (max < n2) then max = n2 end

	for i = 1, max, 1 do
		local s1 = tonumber(av1[i] or 0) or 0
		local s2 = tonumber(av2[i] or 0) or 0

		if comp == "~=" and (s1 ~= s2) then return true end
		if (comp == "<" or comp == "<=") and (s1 < s2) then return true end
		if (comp == ">" or comp == ">=") and (s1 > s2) then return true end
		if (s1 ~= s2) then return false end
	end

	return not (comp == "<" or comp == ">")
end

function cacheFileCompareToLogic(file, str)
	local result = nil
	if file and str then
		local file_str = fs.readfile(file) or ""

		if file_str ~= str then
			fs.remove(file)
			result = false
		else
			result = true
		end

		local f_out = io.open(file, "w")
		if f_out then
			f_out:write(str)
			f_out:close()
		end
	end
	return result
end

function is_js_luci()
	return sys.call('[ -f "/www/luci-static/resources/uci.js" ]') == 0
end

function set_apply_on_parse(map)
	if not map then
		return
	end
	local lang = uci:get("luci", "main", "lang") or "auto"
	if lang == "auto" then
		local http = require "luci.http"
		local aclang = http.getenv("HTTP_ACCEPT_LANGUAGE") or ""
		for lpat in aclang:gmatch("[%w-]+") do
			lpat = lpat and lpat:gsub("-", "_")
			if uci:get("luci", "languages", lpat) then
				lang = lpat
				break
			end
			lpat = lpat and lpat:lower()
			if uci:get("luci", "languages", lpat) then
				lang = lpat
				break
			end
		end
		if lang ~= "auto" and uci:get(appname, "@global[0]", "auto_lang") ~= lang then
			sh_uci_set(appname, "@global[0]", "auto_lang", lang, true)
		end
	end
	if is_js_luci() == true then
		local hide_popup_box = nil
		if hide_popup_box == true then
			map.apply_on_parse = false
			map.on_after_apply = function(self)
				if self.redirect then
					os.execute("sleep 1")
					luci.http.redirect(self.redirect)
				end
			end
		else
			apply_redirect(map)
			local old = map.on_after_save
			map.on_after_save = function(self)
				if old then old(self) end
				map:set("@global[0]", "timestamp", os.time())
			end
			local cbi = require "luci.cbi"
			map:append(cbi.Template(appname .. "/cbi/optimize_cbi_ui"))
		end
	end
end

function luci_types(id, m, s, type_name, option_prefix)
	local rewrite_option_table = {}
	for key, value in pairs(s.fields) do
		if key:find(option_prefix) == 1 then
			if not s.fields[key].not_rewrite then
				if s.fields[key].rewrite_option then
					if not rewrite_option_table[s.fields[key].rewrite_option] then
						rewrite_option_table[s.fields[key].rewrite_option] = 1
					else
						rewrite_option_table[s.fields[key].rewrite_option] = rewrite_option_table[s.fields[key].rewrite_option] + 1
					end
				end

				s.fields[key].cfgvalue = function(self, section)

					if self.custom_cfgvalue then
						return self:custom_cfgvalue(section)
					else
						if self.rewrite_option then
							return m:get(section, self.rewrite_option)
						else
							if self.option:find(option_prefix) == 1 then
								return m:get(section, self.option:sub(1 + #option_prefix))
							end
						end
					end
				end
				s.fields[key].write = function(self, section, value)
					if s.fields["type"]:formvalue(id) == type_name then

						if self.custom_write then
							self:custom_write(section, value)
						else
							if self.rewrite_option then
								m:set(section, self.rewrite_option, value)
							else
								if self.option:find(option_prefix) == 1 then
									m:set(section, self.option:sub(1 + #option_prefix), value)
								end
							end
						end
					end
				end
				s.fields[key].remove = function(self, section)
					if s.fields["type"]:formvalue(id) == type_name then

						if self.custom_remove then
							self:custom_remove(section)
						else
							if self.rewrite_option and rewrite_option_table[self.rewrite_option] == 1 then
								m:del(section, self.rewrite_option)
							else
								if self.option:find(option_prefix) == 1 then
									m:del(section, self.option:sub(1 + #option_prefix))
								end
							end
						end
					end
				end
			end

			local deps = s.fields[key].deps
			if #deps > 0 then
				for index, value in ipairs(deps) do
					deps[index]["type"] = type_name
				end
			else
				s.fields[key]:depends({ type = type_name })
			end
		end
	end
end
function format_go_time(input, default)
	input = input and trim(input)
	local N = 0
	if input and input:match("^%d+$") then
		N = tonumber(input)
	elseif input and input ~= "" then
		for raw_value, unit in input:gmatch("(%d+)%s*([hms])") do
			local value = tonumber(raw_value)
			if unit == "h" then
				N = N + value * 3600
			elseif unit == "m" then
				N = N + value * 60
			elseif unit == "s" then
				N = N + value
			end
		end
	end
	if N <= 0 then
		return default or "0s"
	end
	local result = ""
	local h = math.floor(N / 3600)
	local m = math.floor(N % 3600 / 60)
	local s = N % 60
	if h > 0 then result = result .. h .. "h" end
	if m > 0 then result = result .. m .. "m" end
	if s > 0 or result == "" then result = result .. s .. "s" end
	return result
end

function uci_get_c(section, option)
	if type(section) ~= "string" or section == "" then
		return nil
	end
	if option then
		return uci:get(appname, section, option)
	end
	return uci:get_all(appname, section)
end

function uci_foreach_c(stype, func)
	uci:foreach(appname, stype, func)
end

function UrlEncode(szText)
	if type(szText) ~= "string" then return "" end
	return (szText:gsub("([^%w%-_%.%~])", function(c)
		return string.format("%%%02X", string.byte(c))
	end))
end

function UrlDecode(szText)
	if type(szText) ~= "string" then return "" end
	return (szText:gsub("%+", " "):gsub("%%(%x%x)", function(h)
		return string.char(tonumber(h, 16))
	end))
end

function parseURL(url_str)
	if type(url_str) ~= "string" or url_str == "" then
		return nil
	end
	local res = {}
	local rest = url_str
	local scheme, s_rest = url_str:match("^([%w%.%-%+]+)://(.+)$")
	if scheme then
		res.protocol = scheme
		rest = s_rest
	end
	local authority, path = rest:match("^([^/]+)(.*)$")
	if not authority then
		return nil
	end
	if path and path ~= "" then
		res.pathname = path:match("^([^?#]*)")
	end
	local user_info, host_port = authority:match("^([^@]+)@(.+)$")
	if user_info then
		local u, p = user_info:match("^([^:]+):?(.*)$")
		res.username = u or ""
		res.password = p or ""
	else
		host_port = authority
	end
	local ipv6_host, ipv6_port = host_port:match("^%[(.+)%]:(%d+)$")
	if ipv6_host then
		res.hostname = ipv6_host
		res.port = tonumber(ipv6_port)
	else
		local pure_ipv6 = host_port:match("^%[(.+)%]$")
		if pure_ipv6 then
			res.hostname = pure_ipv6
		else
			local h, p = host_port:match("^([^:]+):(%d+)$")
			if h and p then
				res.hostname = h
				res.port = tonumber(p)
			else
				res.hostname = host_port
			end
		end
	end
	res.host = host_port
	return res
end

function sha256_xray_sb(str)
	if type(str) ~= "string" then return str end
	local decoded = base64Decode(str)
	if decoded and decoded ~= str and #decoded == 32 then return str end
	local hex = str:gsub(":", "")
	if #hex ~= 64 or not hex:match("^[A-Fa-f0-9]+$") then return str end
	local binary = hex:gsub("%x%x", function(byte)
		return string.char(tonumber(byte, 16))
	end)
	return base64Encode(binary)
end

function parse_realm_uri(uri)
	if type(uri) ~= "string" then return nil end
	uri = trim(uri)
	if uri == "" then return nil end
	local scheme = (uri:match("^realm%+http://") and "realm+http") or (uri:match("^realm://") and "realm")
	if not scheme then return nil end
	uri = uri:gsub("^realm%+http://", ""):gsub("^realm://", "")
	local token, server_url, realm_id, query = uri:match("^([^@]+)@([^/]+)/([^?]*)%??(.*)$")
	if not token or not server_url or not realm_id then return nil end
	realm_id = realm_id:gsub("/+$", "")
	local address, port = server_url:match("^%[([^%]]+)%]:(%d+)$")
	if not address then
		address, port = server_url:match("^([^:]+):(%d+)$")
	end
	address = address or server_url:match("^%[([^%]]+)%]$") or server_url
	port = tonumber(port) or (scheme == "realm+http" and 80 or 443)
	local realm = {
		scheme = scheme,
		token = token,
		server_url = server_url,
		address = address,
		port = port,
		realm_id = realm_id
	}
	local stun_servers
	for v in (query or ""):gmatch("[Ss][Tt][Uu][Nn]=([^&]+)") do
		stun_servers = stun_servers or {}
		stun_servers[#stun_servers + 1] = v
	end
	realm.stun_servers = stun_servers
	return realm
end

function get_singbox_tags()
	local file = finded_com("sing-box")
	if not file then return "" end
	local out = sys.exec(util.shellquote(file) .. " version 2>/dev/null")
	if not out then return "" end
	return out:match("Tags:%s*([^\r\n]*)") or ""
end

local function match_node_rule(name, rule)
	if not name then return false end
	if not rule or rule == "" then return true end
	local function split_expr(expr, sep)
		local t = {}
		for raw_part in (expr .. sep):gmatch("(.-)" .. sep:gsub("%W", "%%%1")) do
			local part = trim(raw_part)
			if part ~= "" then
				t[#t + 1] = part
			end
		end
		return t
	end
	local lower_name = name:lower()
	for _, or_part in ipairs(split_expr(rule, "||")) do
		local matched = true
		for _, cond in ipairs(split_expr(or_part, "&&")) do
			local negate = false
			if cond:sub(1, 1) == "!" then
				negate = true
				cond = trim(cond:sub(2))
			end
			local anchor_start = cond:sub(1, 1) == "^"
			if anchor_start then cond = cond:sub(2) end
			local anchor_end = cond:sub(-1) == "$"
			if anchor_end then cond = cond:sub(1, -2) end
			local needle = cond:lower()
			local found = false
			if needle ~= "" then
				if anchor_start and anchor_end then
					found = lower_name == needle
				elseif anchor_start then
					found = lower_name:sub(1, #needle) == needle
				elseif anchor_end then
					found = lower_name:sub(-#needle) == needle
				else
					found = lower_name:find(needle, 1, true) ~= nil
				end
			end
			if negate then found = not found end
			if not found then
				matched = false
				break
			end
		end
		if matched then return true end
	end
	return false
end

function get_batch_nodes(node)
	if not node or not node.node_group or node.node_group == "" then return {} end
	local nodes = {}
	for raw_g in node.node_group:gmatch("%S+") do
		local g = UrlDecode(raw_g)
		for _, v in ipairs(get_valid_nodes()) do
			if v.node_type == "normal" and (not v.chain_proxy or v.chain_proxy == "") then
				local gn = (v.group and v.group ~= "") and v.group or "default"
				if gn:lower() == g:lower() and match_node_rule(v.remarks, node.node_match_rule) then
					nodes[#nodes + 1] = v[".name"]
				end
			end
		end
	end
	return nodes
end

function get_socks_port_by_cache(node_id)
	if not is_safe_id(node_id) then return nil end
	return get_cache_var("node_" .. node_id .. "_socks_port")
end

function set_socks_port_to_cache(node_id, v)
	if not is_safe_id(node_id) then return end
	set_cache_var("node_" .. node_id .. "_socks_port", tostring(v))
end

function get_network_devices()
	local devices = {}
	local seen = {}
	uci:foreach("network", "interface", function(sec)
		local name = sec[".name"]
		if name and name ~= "loopback" and sec.device and sec.device:match("^[%w_%.%-]+$") and not seen[sec.device] then
			seen[sec.device] = true
			devices[#devices + 1] = {
				name = sec.device,
				label = sec.device .. " (" .. name .. ")"
			}
		end
	end)
	local dir = fs.dir("/sys/class/net")
	if dir then
		for name in dir do
			if name ~= "lo" and name:match("^[%w_%.%-]+$") and not seen[name] then
				seen[name] = true
				devices[#devices + 1] = {
					name = name,
					label = name
				}
			end
		end
	end
	table.sort(devices, function(a, b) return a.name < b.name end)
	return devices
end

function apply_redirect(m)
	local tmp_uci_file = "/etc/config/" .. appname .. "_redirect"
	if m.redirect and m.redirect ~= "" then
		if fs.access(tmp_uci_file) then
			local redirect
			for line in io.lines(tmp_uci_file) do
				redirect = line:match("option%s+url%s+['\"]([^'\"]+)['\"]")
				if redirect and redirect ~= "" then break end
			end
			if redirect and redirect ~= "" then
				sys.call("/bin/rm -f " .. tmp_uci_file)
				luci.http.redirect(redirect)
			end
		else
			fs.writefile(tmp_uci_file, "config redirect\n")
		end
		m.on_after_save = function(self)
			local redirect = self.redirect
			if redirect and redirect ~= "" then
				uci:set(appname .. "_redirect", "@redirect[0]", "url", redirect)
			end
		end
	else
		sys.call("/bin/rm -f " .. tmp_uci_file)
	end
end
