module("luci.passwall2.util_geodata", package.seeall)
local api = require "luci.passwall2.api"
local appname = api.appname
local uci = api.uci
local fs = api.fs
local util = api.util

GEO_DIR = "/usr/share/v2ray"
SRS_DIR = "/usr/share/sing-box"
MAX_BYTES = 62 * 1024 * 1024
MAX_URL_BYTES = 2048

local parse_cache = {}

local function read_varint(data, pos, endpos)
	local value = 0
	local multiplier = 1
	for i = 1, 10 do
		if pos > endpos then
			return nil
		end
		local byte = data:byte(pos)
		pos = pos + 1
		value = value + (byte % 128) * multiplier
		if byte < 128 then
			if value > 4294967295 then
				return nil
			end
			return value, pos
		end
		multiplier = multiplier * 128
	end
	return nil
end

local function parse_fields(data, startpos, endpos, handler)
	local pos = startpos
	while pos <= endpos do
		local key
		key, pos = read_varint(data, pos, endpos)
		if not key then
			return false
		end
		local field = math.floor(key / 8)
		local wire = key % 8
		if field < 1 or field > 536870911 then
			return false
		end
		if wire == 0 then
			local value
			value, pos = read_varint(data, pos, endpos)
			if value == nil then
				return false
			end
			if handler(field, wire, value) == false then
				return false
			end
		elseif wire == 2 then
			local length
			length, pos = read_varint(data, pos, endpos)
			if length == nil or length > endpos - pos + 1 then
				return false
			end
			local value_start = pos
			local value_end = pos + length - 1
			pos = pos + length
			if handler(field, wire, value_start, value_end) == false then
				return false
			end
		elseif wire == 1 then
			if endpos - pos + 1 < 8 then
				return false
			end
			if handler(field, wire, pos, pos + 7) == false then
				return false
			end
			pos = pos + 8
		elseif wire == 5 then
			if endpos - pos + 1 < 4 then
				return false
			end
			if handler(field, wire, pos, pos + 3) == false then
				return false
			end
			pos = pos + 4
		else
			return false
		end
	end
	return pos == endpos + 1
end

local function valid_tag(tag)
	return type(tag) == "string" and #tag >= 1 and #tag <= 64
		and tag:match("^[A-Za-z0-9_!%-]+$") ~= nil
end

local function valid_record(data, startpos, endpos, kind)
	if kind == "ip" then
		local ip_length = nil
		local prefix = nil
		local ok = parse_fields(data, startpos, endpos, function(field, wire, a, b)
			if field == 1 then
				if wire ~= 2 then
					return false
				end
				ip_length = b - a + 1
				if ip_length ~= 4 and ip_length ~= 16 then
					return false
				end
			elseif field == 2 then
				if wire ~= 0 then
					return false
				end
				prefix = a
			end
			return true
		end)
		if not ok or not ip_length or prefix == nil then
			return false
		end
		return prefix <= ip_length * 8
	elseif kind == "site" then
		local value = nil
		local ok = parse_fields(data, startpos, endpos, function(field, wire, a, b)
			if field == 1 then
				if wire ~= 0 or a > 3 then
					return false
				end
			elseif field == 2 then
				if wire ~= 2 then
					return false
				end
				value = data:sub(a, b)
			elseif field == 3 then
				if wire ~= 2 then
					return false
				end
			end
			return true
		end)
		if not ok or not value or #value < 1 or #value > 1024 then
			return false
		end
		return value:find("[%c%s]") == nil
	end
	return false
end

function parse_dat_data(data, kind, full)
	if type(data) ~= "string" or #data < 2 or #data > MAX_BYTES then
		return nil
	end
	if kind ~= "ip" and kind ~= "site" then
		return nil
	end
	local tags = {}
	local seen = {}
	local records = 0
	local ok = parse_fields(data, 1, #data, function(field, wire, entry_start, entry_end)
		if field ~= 1 or wire ~= 2 or entry_end < entry_start then
			return false
		end
		local tag = nil
		local entry_records = 0
		local entry_ok = parse_fields(data, entry_start, entry_end, function(efield, ewire, a, b)
			if efield == 1 then
				if ewire ~= 2 or tag ~= nil then
					return false
				end
				tag = data:sub(a, b)
				if not valid_tag(tag) then
					return false
				end
			elseif efield == 2 then
				if ewire ~= 2 or b < a then
					return false
				end
				entry_records = entry_records + 1
				if full or entry_records == 1 then
					if not valid_record(data, a, b, kind) then
						return false
					end
				end
			elseif efield == 3 then
				if kind == "ip" and ewire ~= 0 then
					return false
				end
				if kind == "site" then
					return false
				end
			end
			return true
		end)
		if not entry_ok or not tag or entry_records < 1 then
			return false
		end
		records = records + entry_records
		local key = tag:lower()
		if not seen[key] then
			seen[key] = true
			tags[#tags + 1] = tag
		end
		return true
	end)
	if not ok or #tags < 1 or records < 1 then
		return nil
	end
	return tags, records
end

function parse_dat_file(path, kind, full)
	local stat = fs.lstat(path)
	if not stat or stat.type ~= "reg" then
		return nil, "missing"
	end
	if not stat.size or stat.size < 2 or stat.size > MAX_BYTES then
		return nil, "invalid"
	end
	local cache_key = path .. "|" .. kind .. "|" .. tostring(full and 1 or 0)
		.. "|" .. tostring(stat.size) .. "|" .. tostring(stat.mtime or 0)
	local cached = parse_cache[cache_key]
	if cached then
		return cached.tags, cached.records
	end
	local data = fs.readfile(path)
	if not data or #data ~= stat.size then
		return nil, "invalid"
	end
	local tags, records = parse_dat_data(data, kind, full)
	if not tags then
		return nil, "invalid"
	end
	parse_cache[cache_key] = { tags = tags, records = records }
	return tags, records
end

local function parse_geofile_token(token, kind)
	local inverse = false
	local rest = token
	if kind == "ip" and rest:sub(1, 1) == "!" then
		inverse = true
		rest = rest:sub(2)
	end
	if rest:sub(1, 8) ~= "geofile:" then
		return nil
	end
	local body = rest:sub(9)
	local basename, tag, attr = body:match("^([A-Za-z0-9_%-]+):([A-Za-z0-9_!%-]+)@([A-Za-z0-9_%-]+)$")
	if not basename then
		basename, tag = body:match("^([A-Za-z0-9_%-]+):([A-Za-z0-9_!%-]+)$")
	end
	if not basename then
		basename, attr = body:match("^([A-Za-z0-9_%-]+)@([A-Za-z0-9_%-]+)$")
	end
	if not basename then
		basename = body:match("^([A-Za-z0-9_%-]+)$")
	end
	if not basename or #basename > 64 then
		return false
	end
	if attr and kind ~= "site" then
		return false
	end
	return {
		basename = basename,
		tag = tag,
		attr = attr,
		inverse = inverse
	}
end

local function parse_ext_token(token, kind)
	local inverse = false
	local rest = token
	if kind == "ip" and rest:sub(1, 1) == "!" then
		inverse = true
		rest = rest:sub(2)
	end
	if rest:sub(1, 4) ~= "ext:" then
		return nil
	end
	local body = rest:sub(5)
	local basename, tag, attr = body:match("^([A-Za-z0-9_%-]+)%.dat:([A-Za-z0-9_!%-]+)@([A-Za-z0-9_%-]+)$")
	if not basename then
		basename, tag = body:match("^([A-Za-z0-9_%-]+)%.dat:([A-Za-z0-9_!%-]+)$")
	end
	if not basename or #basename > 64 then
		return false
	end
	if attr and kind ~= "site" then
		return false
	end
	return {
		basename = basename,
		tag = tag,
		attr = attr,
		inverse = inverse
	}
end

function is_valid_token(token, kind)
	if type(token) ~= "string" then
		return false
	end
	local parsed = parse_geofile_token(token, kind)
	if parsed ~= nil then
		return parsed ~= false
	end
	parsed = parse_ext_token(token, kind)
	if parsed ~= nil then
		return parsed ~= false
	end
	return false
end

local function expand_parsed(parsed, kind)
	local filename = parsed.basename .. ".dat"
	local path = GEO_DIR .. "/" .. filename
	local tags, err = parse_dat_file(path, kind, false)
	if not tags then
		return {}, err
	end
	local prefix = parsed.inverse and "!" or ""
	local suffix = parsed.attr and ("@" .. parsed.attr) or ""
	if parsed.tag then
		local wanted = parsed.tag:lower()
		for _, tag in ipairs(tags) do
			if tag:lower() == wanted then
				return { prefix .. "ext:" .. filename .. ":" .. tag .. suffix }
			end
		end
		return {}, "tag_not_found"
	end
	local result = {}
	for _, tag in ipairs(tags) do
		result[#result + 1] = prefix .. "ext:" .. filename .. ":" .. tag .. suffix
	end
	return result
end

function process_token(token, kind)
	if type(token) ~= "string" then
		return {}
	end
	local parsed = parse_geofile_token(token, kind)
	if parsed == nil then
		parsed = parse_ext_token(token, kind)
	end
	if parsed == nil then
		return { token }
	end
	if parsed == false then
		api.log(0, "GeoData: ignoring invalid rule reference " .. token:gsub("[%c]", ""))
		return {}
	end
	local result, err = expand_parsed(parsed, kind)
	if #result == 0 then
		local reason = "invalid GeoData file"
		if err == "missing" then
			reason = "GeoData file not found"
		elseif err == "tag_not_found" then
			reason = "GeoData category not found"
		end
		api.log(0, "GeoData: ignoring " .. token:gsub("[%c]", "") .. " (" .. reason .. ")")
	end
	return result
end

function validate_url(url, ext)
	ext = ext == "srs" and "srs" or "dat"
	if type(url) ~= "string" or url == "" or #url > MAX_URL_BYTES then
		return false, "Invalid URL."
	end
	if url:find("[%c%s\"'`<>\\|%^%{%}]") then
		return false, "Invalid URL."
	end
	local scheme, authority, path = url:match("^([A-Za-z][A-Za-z0-9+.-]*)://([^/?#]+)(/[^?#]*)")
	if not scheme then
		return false, "Invalid URL."
	end
	scheme = scheme:lower()
	if scheme ~= "http" and scheme ~= "https" then
		return false, "Only HTTP and HTTPS URLs are allowed."
	end
	if url:find("#", 1, true) then
		return false, "Invalid URL."
	end
	if authority:find("@", 1, true) then
		return false, "URLs with embedded credentials are not allowed."
	end
	local host = nil
	local port = nil
	if authority:sub(1, 1) == "[" then
		host, port = authority:match("^%[(.-)%]:([0-9]+)$")
		if not host then
			host = authority:match("^%[(.-)%]$")
		end
		if not host or not api.datatypes.ip6addr(host) then
			return false, "Invalid URL host."
		end
	else
		host, port = authority:match("^([^:]+):([0-9]+)$")
		if not host then
			host = authority
			if host:find(":", 1, true) then
				return false, "Invalid URL host."
			end
		end
		if not (api.datatypes.hostname(host) or api.datatypes.ip4addr(host)) then
			return false, "Invalid URL host."
		end
	end
	if port then
		port = tonumber(port)
		if not port or port < 1 or port > 65535 then
			return false, "Invalid URL port."
		end
	end
	local lower_path = path:lower()
	if lower_path:sub(-4) ~= "." .. ext then
		return false, "Only ." .. ext .. " file URLs are allowed."
	end
	if lower_path:find("%%2f") or lower_path:find("%%5c") or lower_path:find("%%00") then
		return false, "Invalid URL path."
	end
	local filename = path:match("/([^/]+)$") or ""
	if not filename:lower():match("^[A-Za-z0-9_%-]+%." .. ext .. "$") then
		return false, "Invalid ." .. ext .. " filename in URL."
	end
	return true
end

local function ensure_dir(dir)
	local stat = fs.lstat(dir)
	if stat then
		return stat.type == "dir"
	end
	fs.mkdir(dir)
	stat = fs.lstat(dir)
	return stat ~= nil and stat.type == "dir"
end

function validate_srs_data(data)
	if type(data) ~= "string" or #data < 6 or #data > MAX_BYTES then
		return false
	end
	if data:sub(1, 3) ~= "SRS" then
		return false
	end
	local version = data:byte(4)
	if version < 1 or version > 3 then
		return false
	end
	local cmf = data:byte(5)
	local flg = data:byte(6)
	if cmf % 16 ~= 8 or (cmf * 256 + flg) % 31 ~= 0 then
		return false
	end
	return true
end

local function validate_srs_file(path)
	local file = io.open(path, "rb")
	if not file then
		return false
	end
	local head = file:read(6) or ""
	local size = file:seek("end")
	file:close()
	if not size or size < 6 or size > MAX_BYTES then
		return false
	end
	return validate_srs_data(head .. string.rep("\0", 0)) and #head == 6
end

function saved_core()
	local core = api.uci_get_type("global_rules", "geodata_core", "xray") or "xray"
	return core == "singbox" and "singbox" or "xray"
end


local function store_url(option, url)
	local section = nil
	uci:foreach(appname, "global_rules", function(t)
		if not section then
			section = t[".name"]
		end
	end)
	if not section then
		section = uci:add(appname, "global_rules")
	end
	if section then
		uci:set(appname, section, option, url)
		api.uci_save(uci, appname, true, false)
	end
end

function download_one(url, kind, core)
	local is_srs = core == "singbox"
	local ext = is_srs and "srs" or "dat"
	local dir = is_srs and SRS_DIR or GEO_DIR
	local dest_name = (kind == "ip" and "geoip." or "geosite.") .. ext
	local option = (kind == "ip" and "geoip_" or "geosite_") .. ext .. "_url"
	local valid, message = validate_url(url, ext)
	if not valid then
		return false, message
	end
	if not ensure_dir(dir) then
		return false, "GeoData directory is not available."
	end
	store_url(option, url)
	local dest = dir .. "/" .. dest_name
	local code, tmp = api.exec_call("mktemp " .. util.shellquote(dir .. "/." .. dest_name .. ".tmp.XXXXXX"))
	tmp = api.trim(tmp or "")
	if code ~= 0 or tmp:sub(1, #dir + 1) ~= dir .. "/" then
		return false, "Could not create a temporary file."
	end
	local cmd = "( ulimit -f 131072; exec curl -sS -L --max-redirs 5 --connect-timeout 10 --max-time 180"
		.. " --speed-limit 1024 --speed-time 30"
		.. " --proto " .. util.shellquote("=http,https")
		.. " --proto-redir " .. util.shellquote("=http,https")
		.. " --max-filesize " .. tostring(MAX_BYTES)
		.. " -A " .. util.shellquote("PassWall2-GeoData/1.0")
		.. " -o " .. util.shellquote(tmp)
		.. " -w " .. util.shellquote("%{http_code}\n%{url_effective}\n%{size_download}")
		.. " " .. util.shellquote(url) .. " )"
	local curl_code, output = api.exec_call(cmd)
	local http_code, effective_url, size = (output or ""):match("^(%d+)\n([^\n]*)\n(%d+)")
	http_code = tonumber(http_code)
	size = tonumber(size)
	if curl_code ~= 0 or not http_code or http_code < 200 or http_code >= 300 then
		fs.remove(tmp)
		return false, "Download failed."
	end
	local effective_valid, effective_message = validate_url(effective_url or "", ext)
	if not effective_valid then
		fs.remove(tmp)
		return false, "Redirected URL was rejected: " .. effective_message
	end
	if not size or size < 2 or size > MAX_BYTES then
		fs.remove(tmp)
		return false, "Downloaded file has an invalid size."
	end
	local categories = nil
	if is_srs then
		if not validate_srs_file(tmp) then
			fs.remove(tmp)
			return false, "Downloaded file is not a valid " .. (kind == "ip" and "GeoIP" or "GeoSite") .. " SRS rule-set."
		end
	else
		local tags = parse_dat_file(tmp, kind, true)
		if not tags then
			fs.remove(tmp)
			return false, "Downloaded file is not a valid " .. (kind == "ip" and "GeoIP" or "GeoSite") .. " database."
		end
		categories = #tags
	end
	api.sys.call("chmod 644 " .. util.shellquote(tmp))
	if not os.rename(tmp, dest) then
		fs.remove(tmp)
		return false, "Could not install the downloaded file."
	end
	api.log(0, "GeoData: updated " .. dest_name .. " (" .. tostring(size) .. " bytes" .. (categories and (", " .. tostring(categories) .. " categories") or "") .. ")")
	return true, size
end

function file_info(kind, core)
	local is_srs = core == "singbox"
	local name = (kind == "ip" and "geoip." or "geosite.") .. (is_srs and "srs" or "dat")
	local stat = fs.lstat((is_srs and SRS_DIR or GEO_DIR) .. "/" .. name)
	if not stat or stat.type ~= "reg" then
		return { exists = false }
	end
	return {
		exists = true,
		size = stat.size or 0,
		mtime = stat.mtime or 0
	}
end

function saved_urls()
	return {
		geoip_url = api.uci_get_type("global_rules", "geoip_dat_url", "") or "",
		geosite_url = api.uci_get_type("global_rules", "geosite_dat_url", "") or "",
		geoip_srs_url = api.uci_get_type("global_rules", "geoip_srs_url", "") or "",
		geosite_srs_url = api.uci_get_type("global_rules", "geosite_srs_url", "") or "",
		core = saved_core()
	}
end

local function detect_kind(path)
	local file = io.open(path, "rb")
	if not file then
		return nil
	end
	local data = file:read(65536) or ""
	file:close()
	if #data < 2 then
		return nil
	end
	local key, pos = read_varint(data, 1, #data)
	if not key or math.floor(key / 8) ~= 1 or key % 8 ~= 2 then
		return nil
	end
	local entry_length
	entry_length, pos = read_varint(data, pos, #data)
	if not entry_length or entry_length < 1 then
		return nil
	end
	local entry_end = math.min(pos + entry_length - 1, #data)
	local tag = nil
	while pos <= entry_end do
		local field_key
		field_key, pos = read_varint(data, pos, entry_end)
		if not field_key then
			return nil
		end
		local field = math.floor(field_key / 8)
		local wire = field_key % 8
		if wire == 2 then
			local length
			length, pos = read_varint(data, pos, entry_end)
			if not length or length > entry_end - pos + 1 then
				return nil
			end
			local value_start = pos
			local value_end = pos + length - 1
			pos = pos + length
			if field == 1 then
				tag = data:sub(value_start, value_end)
				if not valid_tag(tag) then
					return nil
				end
			elseif field == 2 then
				if not tag then
					return nil
				end
				if valid_record(data, value_start, value_end, "ip") then
					return "ip"
				end
				if valid_record(data, value_start, value_end, "site") then
					return "site"
				end
				return nil
			end
		elseif wire == 0 then
			local value
			value, pos = read_varint(data, pos, entry_end)
			if value == nil then
				return nil
			end
		elseif wire == 1 then
			pos = pos + 8
		elseif wire == 5 then
			pos = pos + 4
		else
			return nil
		end
	end
	return nil
end

function list_files()
	local result = {}
	local dir_stat = fs.lstat(GEO_DIR)
	if not dir_stat or dir_stat.type ~= "dir" then
		return result
	end
	local ok, iterator = pcall(fs.dir, GEO_DIR)
	if not ok or type(iterator) ~= "function" then
		return result
	end
	for name in iterator do
		if type(name) == "string" and name:sub(1, 1) ~= "."
			and name:lower():sub(-4) == ".dat" and #result < 100 then
			local path = GEO_DIR .. "/" .. name
			local stat = fs.lstat(path)
			if stat and (stat.type == "reg" or stat.type == "lnk") then
				local is_symlink = stat.type == "lnk"
				local target_stat = is_symlink and fs.stat(path) or stat
				local size = target_stat and target_stat.size or 0
				local oversized = size > MAX_BYTES
				local kind = nil
				if not is_symlink and not oversized and size >= 2 then
					kind = detect_kind(path)
				end
				local basename = name:sub(1, -5)
				local reference = ""
				if basename:match("^[A-Za-z0-9_%-]+$") and #basename <= 64 then
					reference = "geofile:" .. basename
				end
				result[#result + 1] = {
					name = name,
					size = size,
					kind = kind or "",
					valid = kind ~= nil and not oversized and not is_symlink,
					oversized = oversized,
					symlink = is_symlink,
					reference = reference
				}
			end
		end
	end
	table.sort(result, function(a, b)
		local rank = { ["geoip.dat"] = 1, ["geosite.dat"] = 2 }
		local rank_a = rank[a.name:lower()] or 3
		local rank_b = rank[b.name:lower()] or 3
		if rank_a ~= rank_b then
			return rank_a < rank_b
		end
		return a.name:lower() < b.name:lower()
	end)
	return result
end

function list_srs_files()
	local result = {}
	local dir_stat = fs.lstat(SRS_DIR)
	if not dir_stat or dir_stat.type ~= "dir" then
		return result
	end
	local ok, iterator = pcall(fs.dir, SRS_DIR)
	if not ok or type(iterator) ~= "function" then
		return result
	end
	for name in iterator do
		if type(name) == "string" and name:sub(1, 1) ~= "."
			and name:lower():sub(-4) == ".srs" and #result < 100 then
			local path = SRS_DIR .. "/" .. name
			local stat = fs.lstat(path)
			if stat and (stat.type == "reg" or stat.type == "lnk") then
				local is_symlink = stat.type == "lnk"
				local target_stat = is_symlink and fs.stat(path) or stat
				local size = target_stat and target_stat.size or 0
				local oversized = size > MAX_BYTES
				local valid = false
				if not is_symlink and not oversized and size >= 6 then
					valid = validate_srs_file(path)
				end
				local reference = ""
				if name:match("^[A-Za-z0-9_%-]+%.srs$") and #name <= 68 then
					reference = "rule-set:local:" .. SRS_DIR .. "/" .. name
				end
				result[#result + 1] = {
					name = name,
					size = size,
					kind = valid and "srs" or "",
					valid = valid,
					oversized = oversized,
					symlink = is_symlink,
					reference = reference
				}
			end
		end
	end
	table.sort(result, function(a, b)
		local rank = { ["geoip.srs"] = 1, ["geosite.srs"] = 2 }
		local rank_a = rank[a.name:lower()] or 3
		local rank_b = rank[b.name:lower()] or 3
		if rank_a ~= rank_b then
			return rank_a < rank_b
		end
		return a.name:lower() < b.name:lower()
	end)
	return result
end

function delete_file(core, name)
	local dir, ext
	if core == "singbox" then
		dir, ext = SRS_DIR, "srs"
	elseif core == "xray" then
		dir, ext = GEO_DIR, "dat"
	else
		return false, "Invalid core."
	end
	if type(name) ~= "string" or #name > 68
		or not name:match("^[A-Za-z0-9_%-]+%." .. ext .. "$") then
		return false, "Invalid file name."
	end
	local dir_stat = fs.lstat(dir)
	if not dir_stat or dir_stat.type ~= "dir" then
		return false, "GeoData directory not found."
	end
	local path = dir .. "/" .. name
	local stat = fs.lstat(path)
	if not stat then
		return false, "File not found."
	end
	if stat.type ~= "reg" and stat.type ~= "lnk" then
		return false, "Refusing to delete a non-regular file."
	end
	if not fs.remove(path) then
		return false, "Could not delete the file."
	end
	return true, name .. " deleted."
end
