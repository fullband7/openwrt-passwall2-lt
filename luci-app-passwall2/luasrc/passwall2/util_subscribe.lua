module("luci.passwall2.util_subscribe", package.seeall)
local api = require "luci.passwall2.api"
local appname = api.appname
local uci = api.uci
local fs = api.fs
local util = api.util
local datatypes = api.datatypes
local link_util = require "luci.passwall2.util_link"

MAX_BYTES = 2 * 1024 * 1024
MAX_LINES = 2000
MAX_NODES = 500
LOCK_FILE = "/var/lock/passwall2_subscribe.lock"

function sanitize_group(v)
	v = api.trim(tostring(v or ""))
	v = v:gsub("[%c<>\"'&`$\\]", "")
	if #v > 64 then
		v = v:sub(1, 64)
	end
	return v
end

local function sanitize_field(v)
	v = tostring(v):gsub("[%z\r\n]", "")
	if #v > 65536 then
		v = v:sub(1, 65536)
	end
	return v
end

function import_link_node(line, group, sub_id)
	local ok, type_name, fields, remark = pcall(link_util.parse_link, line)
	if not (ok and type_name and fields) then
		return false
	end
	local addr = fields.address
	local port = tonumber(fields.port)
	local addr_ok = type(addr) == "string" and addr ~= "" and addr ~= "127.0.0.1" and addr ~= "localhost"
		and (datatypes.hostname(addr) or api.is_ip(addr))
	if not (addr_ok and port and port >= 1 and port <= 65535) then
		return false
	end
	local uuid = api.gen_short_uuid()
	uci:section(appname, "nodes", uuid)
	uci:set(appname, uuid, "type", type_name)
	uci:set(appname, uuid, "remarks", (remark and remark ~= "") and sanitize_field(remark) or uuid)
	if group and group ~= "" then
		uci:set(appname, uuid, "group", group)
	end
	if sub_id then
		uci:set(appname, uuid, "subscribe_id", sub_id)
		uci:set(appname, uuid, "add_mode", "2")
	end
	for k, v in pairs(fields) do
		if v ~= nil and v ~= "" and k:match("^[%w_]+$") then
			uci:set(appname, uuid, k, sanitize_field(v))
		end
	end
	return true
end

local function looks_like_links(s)
	if type(s) ~= "string" then
		return false
	end
	local schemes = {
		"vmess://", "vless://", "trojan://", "ss://", "hysteria2://", "hy2://",
		"hysteria://", "tuic://", "anytls://", "naive://", "naive+https://",
		"naive+quic://", "snell://", "masque://", "wireguard://", "wg://",
		"socks://", "socks5://", "http://", "https://"
	}
	for _, scheme in ipairs(schemes) do
		if s:find(scheme, 1, true) then
			return true
		end
	end
	return false
end

function is_valid_url(u)
	if type(u) ~= "string" or u == "" or #u > 2048 then
		return false
	end
	if u:find("%c") then
		return false
	end
	local rest = u:match("^https?://(.+)$")
	if not rest then
		return false
	end
	local host = rest:match("^([^/?#]+)")
	if not host or host == "" then
		return false
	end
	if host:find("[%s'\"`$();&|<>\\]") then
		return false
	end
	return true
end

local function group_exists(name)
	local exists = false
	uci:foreach(appname, "subscribe_list", function(t)
		if t.group == name then
			exists = true
		end
	end)
	return exists
end

function derive_group(u)
	local host = u:match("^https?://([^/:?#]+)") or ""
	host = host:gsub("^www%.", "")
	host = host:gsub("[^%w%.%-]", "")
	if host == "" then
		host = "subscription"
	end
	if #host > 40 then
		host = host:sub(1, 40)
	end
	local candidate, n = host, 1
	while group_exists(candidate) do
		n = n + 1
		candidate = host .. "-" .. n
	end
	return candidate
end

local function curl_fetch(url_str, out_file)
	fs.remove(out_file)
	local cmd = "curl -sS -L --max-redirs 5 --connect-timeout 8 --max-time 20"
		.. " --proto " .. util.shellquote("=http,https")
		.. " --proto-redir " .. util.shellquote("=http,https")
		.. " --max-filesize " .. tostring(MAX_BYTES)
		.. " -A " .. util.shellquote("PassWall2-Foxhound/1.0")
		.. " -o " .. util.shellquote(out_file)
		.. " -w " .. util.shellquote("%{http_code}")
		.. " " .. util.shellquote(url_str)
	local ok, return_code, http_code_str = pcall(api.exec_call, cmd)
	if not ok then
		return false, "No response from the link."
	end
	local http_code = tonumber(http_code_str)
	if not fs.access(out_file) then
		return false, "No response from the link."
	end
	if return_code ~= 0 or not http_code or http_code < 200 or http_code >= 300 then
		return false, "No response from the link."
	end
	return true, nil
end

local function build_nodes(sub_id, group, out_file)
	local raw = fs.readfile(out_file) or ""
	raw = api.trim(raw)
	if raw == "" then
		return 0, 0, "Empty subscription content."
	end
	if #raw > MAX_BYTES then
		raw = raw:sub(1, MAX_BYTES)
	end
	local content = raw
	if not looks_like_links(content) then
		local ok, decoded = pcall(api.base64Decode, raw)
		if ok and decoded and looks_like_links(decoded) then
			content = decoded
		end
	end
	if not looks_like_links(content) then
		return 0, 0, "No valid nodes in subscription content."
	end
	local old_ids = {}
	uci:foreach(appname, "nodes", function(n)
		if n.subscribe_id == sub_id then
			old_ids[#old_ids + 1] = n[".name"]
		end
	end)
	local added, failed, line_count = 0, 0, 0
	for line in content:gmatch("[^\r\n]+") do
		line_count = line_count + 1
		if line_count > MAX_LINES or added >= MAX_NODES then
			break
		end
		local trimmed = api.trim(line)
		if trimmed ~= "" then
			if import_link_node(trimmed, group, sub_id) then
				added = added + 1
			else
				failed = failed + 1
			end
		end
	end
	if added < 1 then
		return 0, failed, "No valid nodes in subscription content."
	end
	for _, id in ipairs(old_ids) do
		uci:delete(appname, id)
	end
	return added, failed, nil
end

local function fetch_and_build(id, url_str, group, apply)
	local tmp_file = "/tmp/passwall2_sub_" .. id
	local fetch_ok, fetch_err = curl_fetch(url_str, tmp_file)
	if not fetch_ok then
		fs.remove(tmp_file)
		return { status = "error", message = fetch_err or "Failed to fetch subscription." }
	end
	local added, failed, build_err = build_nodes(id, group, tmp_file)
	fs.remove(tmp_file)
	if build_err then
		return { status = "error", message = build_err, added = added, failed = failed }
	end
	uci:set(appname, id, "last_update", tostring(os.time()))
	api.uci_save(uci, appname, true, apply)
	return { status = "ok", added = added, failed = failed }
end

function add(url_str)
	url_str = api.trim(url_str or "")
	if not is_valid_url(url_str) then
		return { status = "error", message = "Invalid subscription URL." }
	end
	local duplicate = false
	uci:foreach(appname, "subscribe_list", function(t)
		if t.url == url_str then
			duplicate = true
		end
	end)
	if duplicate then
		return { status = "error", message = "This subscription URL has already been added." }
	end
	local id = api.gen_short_uuid()
	local group = derive_group(url_str)
	uci:section(appname, "subscribe_list", id)
	uci:set(appname, id, "url", url_str)
	uci:set(appname, id, "group", group)
	api.uci_save(uci, appname, true)
	local result = fetch_and_build(id, url_str, group, true)
	result.id = id
	result.group = group
	return result
end

function update_one(id, apply)
	if not api.is_safe_id(id) or uci:get(appname, id) ~= "subscribe_list" then
		return { status = "error", message = "Invalid subscription." }
	end
	local url_str = uci:get(appname, id, "url") or ""
	local group = uci:get(appname, id, "group") or derive_group(url_str)
	if not is_valid_url(url_str) then
		return { status = "error", message = "Invalid subscription URL." }
	end
	local result = fetch_and_build(id, url_str, group, apply)
	result.id = id
	result.group = group
	return result
end

function update_all()
	local ids = {}
	uci:foreach(appname, "subscribe_list", function(t)
		ids[#ids + 1] = t[".name"]
	end)
	local updated, failed = 0, 0
	for _, id in ipairs(ids) do
		local result = update_one(id, false)
		if result.status == "ok" then
			updated = updated + 1
			api.log(0, "Subscription auto-update: " .. tostring(result.group or id)
				.. " updated (" .. tostring(result.added or 0) .. " nodes)")
		else
			failed = failed + 1
			api.log(0, "Subscription auto-update: " .. tostring(result.group or id)
				.. " failed (" .. tostring(result.message or "unknown error") .. ")")
		end
	end
	if updated > 0 then
		api.uci_save(uci, appname, true, true)
	end
	return {
		status = failed == 0 and "ok" or "error",
		total = #ids,
		updated = updated,
		failed = failed
	}
end

function delete(id)
	if api.is_safe_id(id) and uci:get(appname, id) == "subscribe_list" then
		uci:foreach(appname, "nodes", function(n)
			if n.subscribe_id == id then
				uci:delete(appname, n[".name"])
			end
		end)
		uci:delete(appname, id)
		api.uci_save(uci, appname, true, true)
	end
	return { status = "ok" }
end

function reassign_group(id, new_group)
	new_group = sanitize_group(new_group or "")
	if not api.is_safe_id(id) or uci:get(appname, id) ~= "subscribe_list" then
		return { status = "error", message = "Invalid subscription." }
	end
	if new_group == "" then
		return { status = "error", message = "Group name cannot be empty." }
	end
	uci:set(appname, id, "group", new_group)
	uci:foreach(appname, "nodes", function(n)
		if n.subscribe_id == id then
			uci:set(appname, n[".name"], "group", new_group)
		end
	end)
	api.uci_save(uci, appname, true, true)
	return { status = "ok", group = new_group }
end
