module("luci.passwall2.util_link", package.seeall)

local api = require "luci.passwall2.api"
local jsonc = luci.jsonc

local function url_decode(str)
	if not str then return "" end
	str = str:gsub("+", " ")
	str = str:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
	return str
end

local function parse_query(str)
	local t = {}
	if not str or str == "" then return t end
	for pair in str:gmatch("[^&]+") do
		local k, v = pair:match("^([^=]+)=?(.*)$")
		if k and k ~= "" then
			t[url_decode(k)] = url_decode(v or "")
		end
	end
	return t
end

local function split_userinfo_hostport(str)
	local userinfo, hostpart = str:match("^(.-)@(.+)$")
	if not userinfo then return nil, nil, nil end
	local host, port = hostpart:match("^%[(.-)%]:(%d+)$")
	if not host then
		host, port = hostpart:match("^(.-):(%d+)$")
	end
	if not host then return nil, nil, nil end
	return userinfo, host, port
end

local function sanitize_remark(s)
	s = s or ""
	s = s:gsub("[<>\"'&]", "")
	s = s:gsub("[\r\n\t]", " ")
	if #s > 100 then s = s:sub(1, 100) end
	return s
end

local MAX_EXTRA_BYTES = 32768

local blocked_extra_keys = {
	sockopt = true,
	masterkeylog = true,
	certificatefile = true,
	keyfile = true,
}

local function clean_extra(t)
	for k, v in pairs(t) do
		if blocked_extra_keys[tostring(k):lower()] then
			t[k] = nil
		elseif type(v) == "table" then
			clean_extra(v)
			if next(v) == nil then t[k] = nil end
		end
	end
end

local function apply_xhttp_extra(fields, raw)
	if not raw or raw == "" then return true end
	if #raw > MAX_EXTRA_BYTES then return false end
	if not raw:match("^%s*{") then raw = api.base64Decode(raw) end
	local data = jsonc.parse(raw)
	if type(data) ~= "table" then return false end
	local extra = data.extra or data
	if type(extra) ~= "table" then return false end
	clean_extra(extra)
	local download = extra.downloadSettings
	if download ~= nil then
		if type(download) ~= "table" then return false end
		if download.address ~= nil then
			if not api.is_valid_host(download.address) then return false end
			fields.download_address = download.address:gsub("^%[", ""):gsub("%]$", "")
		end
	end
	if next(extra) ~= nil then
		fields.use_xhttp_extra = "1"
		fields.xhttp_extra = api.base64Encode(jsonc.stringify(extra, true))
	end
	return true
end

local transport_map = {
	tcp = "raw", raw = "raw",
	kcp = "mkcp", mkcp = "mkcp",
	ws = "ws", grpc = "grpc",
	httpupgrade = "httpupgrade",
	xhttp = "xhttp", splithttp = "xhttp",
}

local function map_transport(net)
	return transport_map[net or "tcp"] or "raw"
end

local function parse_vmess(link)
	local rest = link:match("^vmess://(.*)$")
	if not rest then return nil, nil, "malformed link" end

	local b64_part, frag = rest:match("^(.-)#(.*)$")
	b64_part = b64_part or rest

	local decoded = api.base64Decode(b64_part)
	local data = jsonc.parse(decoded)
	if not data or not data.add or not data.port then
		return nil, nil, "invalid vmess payload"
	end

	local fields = {
		protocol = "vmess",
		address = data.add,
		port = tostring(data.port),
		uuid = data.id,
		security = (data.scy and data.scy ~= "") and data.scy or "auto",
	}

	local net = data.net or "tcp"
	fields.transport = map_transport(net)

	local host = data.host or ""
	local path = data.path or ""
	if net == "ws" then
		fields.ws_host = host
		fields.ws_path = path
	elseif net == "grpc" then
		fields.grpc_serviceName = (path ~= "" and path) or host
	elseif net == "httpupgrade" then
		fields.httpupgrade_host = host
		fields.httpupgrade_path = path
	elseif net == "xhttp" or net == "splithttp" then
		fields.xhttp_host = host
		fields.xhttp_path = path
	end

	local tls = data.tls or ""
	if tls == "tls" or tls == "reality" then
		fields.tls = "1"
		fields.tls_serverName = (data.sni and data.sni ~= "") and data.sni or host
		if data.fp and data.fp ~= "" then
			fields.utls = "1"
			fields.fingerprint = data.fp
		end
	else
		fields.tls = "0"
	end

	local remark = (data.ps and data.ps ~= "" and data.ps)
		or (frag and url_decode(frag))
		or (data.add .. ":" .. tostring(data.port))
	return fields, sanitize_remark(remark)
end

local function parse_vless_or_trojan(link, scheme)
	local rest = link:match("^%w+://(.*)$")
	if not rest then return nil, nil, "malformed link" end

	local main, frag = rest:match("^(.-)#(.*)$")
	main = main or rest

	local userpart, query = main:match("^(.-)%?(.*)$")
	userpart = (userpart or main):gsub("/$", "")
	query = query or ""

	local userinfo, host, port = split_userinfo_hostport(userpart)
	if not userinfo or not host or not port then
		return nil, nil, "malformed address"
	end

	local q = parse_query(query)
	local fields = {
		address = host,
		port = port,
	}

	if scheme == "vless" then
		fields.protocol = "vless"
		fields.uuid = userinfo
		fields.encryption = (q.encryption and q.encryption ~= "") and q.encryption or "none"
		if q.flow and q.flow ~= "" then
			fields.flow = q.flow
		end
	else
		fields.protocol = "trojan"
		fields.password = userinfo
	end

	local net = q.type or "tcp"
	fields.transport = map_transport(net)
	if net == "ws" then
		fields.ws_host = (q.host and q.host ~= "") and q.host or host
		fields.ws_path = (q.path and q.path ~= "") and q.path or "/"
	elseif net == "grpc" then
		fields.grpc_serviceName = q.serviceName or ""
		if q.mode and q.mode ~= "" then
			fields.grpc_mode = q.mode
		end
	elseif net == "httpupgrade" then
		fields.httpupgrade_host = (q.host and q.host ~= "") and q.host or host
		fields.httpupgrade_path = (q.path and q.path ~= "") and q.path or "/"
	elseif net == "xhttp" or net == "splithttp" then
		fields.xhttp_host = q.host
		fields.xhttp_path = (q.path and q.path ~= "") and q.path or "/"
		if q.mode and q.mode ~= "" then
			fields.xhttp_mode = q.mode
		end
		if not apply_xhttp_extra(fields, q.extra) then
			return nil, nil, "invalid xhttp extra"
		end
	end

	local security = q.security or ""
	if security == "tls" or security == "reality" or (scheme == "trojan" and security == "") then
		fields.tls = "1"
		fields.tls_serverName = (q.sni and q.sni ~= "") and q.sni or host
		if q.alpn and q.alpn ~= "" then
			fields.alpn = q.alpn
		end
		if q.fp and q.fp ~= "" then
			fields.utls = "1"
			fields.fingerprint = q.fp
		end
		if security == "reality" then
			fields.reality = "1"
			fields.reality_publicKey = q.pbk or ""
			fields.reality_shortId = q.sid or ""
			if q.spx and q.spx ~= "" then
				fields.reality_spiderX = q.spx
			end
		else
			fields.reality = "0"
		end
	else
		fields.tls = "0"
	end

	local remark = (frag and url_decode(frag)) or (host .. ":" .. port)
	return fields, sanitize_remark(remark)
end

local function parse_ss(link)
	local rest = link:match("^ss://(.*)$")
	if not rest then return nil, nil, "malformed link" end

	local main, frag = rest:match("^(.-)#(.*)$")
	main = main or rest

	local before_query = main:match("^(.-)%?.*$")
	if before_query then
		main = before_query
	end
	main = main:gsub("/$", "")

	local method, password, host, port

	if main:find("@") then
		local userinfo, hostpart = main:match("^(.-)@(.+)$")
		local h, p = hostpart:match("^(.-):(%d+)$")
		if not h then return nil, nil, "malformed address" end
		local decoded = userinfo:find(":") and userinfo or api.base64Decode(userinfo)
		method, password = decoded:match("^(.-):(.*)$")
		host, port = h, p
	else
		local decoded = api.base64Decode(main)
		method, password, host, port = decoded:match("^(.-):(.-)@(.-):(%d+)$")
	end

	if not method or not host or not port then
		return nil, nil, "malformed ss link"
	end

	local fields = {
		protocol = "shadowsocks",
		address = host,
		port = port,
		ss_method = method,
		password = password,
		tls = "0",
		transport = "raw",
	}

	local remark = (frag and url_decode(frag)) or (host .. ":" .. port)
	return fields, sanitize_remark(remark)
end

local function parse_hysteria2(link)
	local rest = link:match("^%w+://(.*)$")
	if not rest then return nil, nil, "malformed link" end

	local main, frag = rest:match("^(.-)#(.*)$")
	main = main or rest

	local userpart, query = main:match("^(.-)%?(.*)$")
	userpart = (userpart or main):gsub("/$", "")
	query = query or ""

	local password, hostpart = userpart:match("^(.-)@(.+)$")
	if not password then return nil, nil, "malformed address" end
	local host, port = hostpart:match("^(.-):(%d+)$")
	if not host then return nil, nil, "malformed address" end

	local q = parse_query(query)
	local fields = {
		protocol = "hysteria2",
		address = host,
		port = port,
		hysteria2_auth_password = password,
		tls = "1",
		tls_serverName = (q.sni and q.sni ~= "") and q.sni or host,
		tls_allowInsecure = (q.insecure == "1") and "1" or "0",
	}
	if q.obfs and q.obfs ~= "" and q.obfs ~= "none" then
		fields.hysteria2_obfs_type = q.obfs
		if q["obfs-password"] and q["obfs-password"] ~= "" then
			fields.hysteria2_obfs_password = q["obfs-password"]
		end
	end
	if q.mport and q.mport ~= "" then
		fields.hysteria2_hop = q.mport
	end

	local remark = (frag and url_decode(frag)) or (host .. ":" .. port)
	return fields, sanitize_remark(remark)
end

local function has_core(name)
	return api.finded_com(name) ~= nil
end

local function choose_core(kind)
	local setting = api.uci_get_c("@global_subscribe[0]", kind .. "_type")
	if setting == "sing-box" and has_core("sing-box") then
		return "sing-box"
	end
	if setting == "xray" and has_core("xray") then
		return "Xray"
	end
	if has_core("xray") then
		return "Xray"
	end
	if has_core("sing-box") then
		return "sing-box"
	end
	return "Xray"
end

local function finish(kind, fields, remark)
	if not fields then
		return nil, nil, remark
	end
	local core = choose_core(kind)
	if core == "sing-box" then
		if fields.transport == "mkcp" or fields.transport == "xhttp" then
			if has_core("xray") then
				core = "Xray"
			else
				return nil, nil, "transport not supported by sing-box"
			end
		elseif fields.transport == "raw" then
			fields.transport = "tcp"
		end
	end
	return core, fields, remark
end

local function finish_singbox(fields, remark)
	if not fields then
		return nil, nil, remark
	end
	if not has_core("sing-box") then
		return nil, nil, "sing-box not installed"
	end
	return "sing-box", fields, remark
end

local function parse_generic(link, scheme)
	local rest = link:match("^[^:]+://(.*)$")
	if not rest then return nil, nil, "malformed link" end
	local main, frag = rest:match("^(.-)#(.*)$")
	main = main or rest
	local userpart, query = main:match("^(.-)%?(.*)$")
	userpart = (userpart or main):gsub("/$", "")
	query = query or ""
	local q = parse_query(query)
	local userinfo, host, port
	if userpart:find("@") then
		userinfo, host, port = split_userinfo_hostport(userpart)
	else
		host, port = userpart:match("^%[(.-)%]:(%d+)$")
		if not host then
			host, port = userpart:match("^(.-):(%d+)$")
		end
	end
	if not host or not port then
		return nil, nil, "malformed address"
	end
	userinfo = userinfo and url_decode(userinfo) or ""
	local fields = {
		address = host,
		port = port,
		transport = "tcp",
		tls = "0"
	}
	local function set_tls()
		fields.tls = "1"
		fields.tls_serverName = (q.sni and q.sni ~= "" and q.sni) or (q.peer and q.peer ~= "" and q.peer) or host
		if q.insecure == "1" or q.allow_insecure == "1" or q.allowInsecure == "1" then
			fields.tls_allowInsecure = "1"
		end
		if q.alpn and q.alpn ~= "" then
			fields.alpn = q.alpn
		end
	end
	if scheme == "hysteria" then
		fields.protocol = "hysteria"
		set_tls()
		local auth = (q.auth and q.auth ~= "" and q.auth) or userinfo
		if auth and auth ~= "" then
			fields.hysteria_auth_type = "string"
			fields.hysteria_auth_password = auth
		end
		if q.obfsParam and q.obfsParam ~= "" then
			fields.hysteria_obfs = q.obfsParam
		elseif q.obfs and q.obfs ~= "" and q.obfs ~= "none" then
			fields.hysteria_obfs = q.obfs
		end
		fields.hysteria_up_mbps = q.upmbps
		fields.hysteria_down_mbps = q.downmbps
		fields.hysteria_hop = q.mport
	elseif scheme == "tuic" then
		fields.protocol = "tuic"
		set_tls()
		local uuid, password = userinfo:match("^(.-):(.*)$")
		if not uuid then return nil, nil, "malformed tuic link" end
		fields.uuid = uuid
		fields.password = password
		fields.tuic_congestion_control = q.congestion_control
		fields.tuic_udp_relay_mode = q.udp_relay_mode
		if q.alpn and q.alpn ~= "" then
			fields.tuic_alpn = q.alpn
		end
	elseif scheme == "anytls" then
		fields.protocol = "anytls"
		set_tls()
		fields.password = userinfo
	elseif scheme == "naive" or scheme == "naive+https" or scheme == "naive+quic" then
		fields.protocol = "naive"
		set_tls()
		local username, password = userinfo:match("^(.-):(.*)$")
		fields.username = username or userinfo
		fields.password = password or ""
		if scheme == "naive+quic" or q.quic == "1" then
			fields.naive_quic = "1"
		end
	elseif scheme == "snell" then
		fields.protocol = "snell"
		fields.snell_psk = (q.psk and q.psk ~= "" and q.psk) or userinfo
		fields.snell_version = q.version or "4"
		if q.obfs and q.obfs ~= "" and q.obfs ~= "none" then
			fields.snell_obfs_mode = q.obfs
			fields.snell_obfs_host = q["obfs-host"] or q.obfs_host
		end
	elseif scheme == "wireguard" or scheme == "wg" then
		fields.protocol = "wireguard"
		fields.wireguard_secret_key = userinfo
		fields.wireguard_public_key = q.publickey or q.public_key
		fields.wireguard_preSharedKey = q.presharedkey or q.pre_shared_key
		fields.wireguard_local_address = q.address
		fields.wireguard_mtu = q.mtu
		fields.wireguard_reserved = q.reserved
	elseif scheme == "socks" or scheme == "socks5" then
		fields.protocol = "socks"
		local username, password = userinfo:match("^(.-):(.*)$")
		fields.username = username or (userinfo ~= "" and userinfo or nil)
		fields.password = password
	elseif scheme == "http" or scheme == "https" then
		fields.protocol = "http"
		local username, password = userinfo:match("^(.-):(.*)$")
		fields.username = username or (userinfo ~= "" and userinfo or nil)
		fields.password = password
		if scheme == "https" then
			set_tls()
		end
	elseif scheme == "masque" then
		fields.protocol = "masque"
		set_tls()
		fields.wireguard_secret_key = userinfo
		fields.wireguard_public_key = q.publickey or q.public_key
		fields.wireguard_local_address = q.address
		if q.alpn and q.alpn ~= "" then
			fields.alpn = q.alpn
		end
	else
		return nil, nil, "unsupported link scheme"
	end
	local remark = (frag and url_decode(frag)) or (host .. ":" .. port)
	return fields, sanitize_remark(remark)
end

function parse_link(line)
	line = api.trim(line)
	if line == "" then return nil, nil, nil end
	local scheme = line:match("^([%w%+%-%.]+)://")
	if not scheme then
		return nil, nil, "unsupported link scheme"
	end
	scheme = scheme:lower()
	if scheme == "vmess" then
		return finish("vmess", parse_vmess(line))
	elseif scheme == "vless" then
		return finish("vless", parse_vless_or_trojan(line, "vless"))
	elseif scheme == "trojan" then
		return finish("trojan", parse_vless_or_trojan(line, "trojan"))
	elseif scheme == "ss" then
		return finish("ss", parse_ss(line))
	elseif scheme == "hysteria2" or scheme == "hy2" then
		return finish("hysteria2", parse_hysteria2(line))
	elseif scheme == "hysteria" or scheme == "tuic" or scheme == "anytls"
		or scheme == "naive" or scheme == "naive+https" or scheme == "naive+quic"
		or scheme == "snell" or scheme == "masque" then
		return finish_singbox(parse_generic(line, scheme))
	elseif scheme == "wireguard" or scheme == "wg" or scheme == "socks"
		or scheme == "socks5" or scheme == "http" or scheme == "https" then
		return finish("other", parse_generic(line, scheme))
	else
		return nil, nil, "unsupported link scheme"
	end
end
