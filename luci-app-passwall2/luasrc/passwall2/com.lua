local _M = {}

_M.xray = {
	cmd_version = "version | awk '{print $2}' | sed -n 1P",
	default_path = "/usr/bin/xray"
}

_M["sing-box"] = {
	cmd_version = "version | awk 'NR==1{print $3}'",
	default_path = "/usr/bin/sing-box"
}

_M.geoview = {
	cmd_version = "-version 2>/dev/null | awk 'NR==1 && $1==\"Geoview\" {print $2}'",
	default_path = "/usr/bin/geoview"
}

return _M
