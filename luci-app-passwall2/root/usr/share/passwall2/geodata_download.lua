local api = require "luci.passwall2.api"
local geodata = require "luci.passwall2.util_geodata"
local fs = api.fs

local REQUEST_FILE = "/tmp/passwall2_geodata_request.json"
local STATUS_FILE = "/tmp/passwall2_geodata_status.json"

local function write_status(status)
	status.updated = os.time()
	local tmp = STATUS_FILE .. ".tmp"
	if fs.writefile(tmp, api.jsonc.stringify(status)) then
		os.rename(tmp, STATUS_FILE)
	end
end

local raw = fs.readfile(REQUEST_FILE)
fs.remove(REQUEST_FILE)
local request = raw and api.jsonc.parse(raw) or nil
if type(request) ~= "table" then
	write_status({
		state = "done",
		geoip = { state = "error", message = "Invalid download request." },
		geosite = { state = "error", message = "Invalid download request." }
	})
	return
end

local status = {
	state = "running",
	geoip = { state = "pending", message = "" },
	geosite = { state = "pending", message = "" }
}
write_status(status)

local core = request.core == "singbox" and "singbox" or "xray"
local suffix = core == "singbox" and " SRS" or " DAT"
local jobs = {
	{ key = "geoip", kind = "ip", url = request.geoip_url, label = "GeoIP" .. suffix },
	{ key = "geosite", kind = "site", url = request.geosite_url, label = "GeoSite" .. suffix }
}
local any_success = false
for _, job in ipairs(jobs) do
	local url = api.trim(tostring(job.url or ""))
	if url == "" then
		status[job.key] = { state = "skipped", message = job.label .. " skipped." }
	else
		status[job.key] = { state = "running", message = "Downloading " .. job.label .. "..." }
		write_status(status)
		local ok, result = geodata.download_one(url, job.kind, core)
		if ok then
			any_success = true
			status[job.key] = {
				state = "ok",
				message = job.label .. " downloaded successfully.",
				size = result
			}
		else
			status[job.key] = {
				state = "error",
				message = job.label .. ": " .. tostring(result or "Download failed.")
			}
		end
	end
	write_status(status)
end

status.state = "done"
if any_success and api.sys.call("pgrep -f '/tmp/etc/passwall2/bin/' >/dev/null 2>&1") == 0 then
	status.message = "Service restarting to load the new GeoData."
	write_status(status)
	api.sys.call("/etc/init.d/passwall2 reload >/dev/null 2>&1 &")
else
	write_status(status)
end
