-- Tests web/ax10.lua's checks of the discovery settings the dashboard saves (iot_mdns,
-- iot_mdns_services). Cut out of the real file (the rest needs LuCI).
-- Run: lua tests/mdns_settings.lua web/ax10.lua
local src = assert(io.open(arg[1] or "web/ax10.lua")):read("*a")
local a = assert(src:find("-- [mdns_clean]", 1, true))
local b = assert(src:find("-- [/mdns_clean]", 1, true))
local M = assert((loadstring or load)(src:sub(a, b - 1)
    .. "\nreturn { clean_mdns = clean_mdns, clean_services = clean_services, MDNS_SVC_DEFAULT = MDNS_SVC_DEFAULT }"))()
local fails = 0
local function check(name, r, want, want_bad)
    local got, bad = r[1], r[2]
    if got ~= want or (want_bad and bad ~= want_bad) then
        fails = fails + 1
        print(("FAIL: %s: got %s (%s), want %s (%s)"):format(name, tostring(got), tostring(bad), tostring(want), tostring(want_bad)))
    end
end
local GW = "192.168.50.1"
local function m(s) return M.clean_mdns(s, GW) end
check("off", {m("")}, "")
check("all", {m("all")}, "all")
check("all wins over addresses", {m("192.168.50.137 all")}, "all")
check("addresses, duplicates dropped", {m(" 192.168.50.137  192.168.50.170 192.168.50.137 ")}, "192.168.50.137 192.168.50.170")
check("home address refused", {m("192.168.0.55")}, nil, "192.168.0.55")
check("the router itself refused", {m("192.168.50.1")}, nil, "192.168.50.1")
check("not an address", {m("192.168.50.x")}, nil, "192.168.50.x")
check("leading zero (octal to iptables)", {m("192.168.50.070")}, nil, "192.168.50.070")
check("out of range", {m("192.168.50.300")}, nil, "192.168.50.300")
check("shell characters", {m("192.168.50.5;reboot")}, nil, "192.168.50.5;reboot")
check("another IoT subnet", {M.clean_mdns("10.0.5.7", "10.0.5.1")}, "10.0.5.7")

local s = M.clean_services
check("default is valid", {s(M.MDNS_SVC_DEFAULT)}, M.MDNS_SVC_DEFAULT)
check("adds one", {s(M.MDNS_SVC_DEFAULT .. " _ewelink._tcp")}, M.MDNS_SVC_DEFAULT .. " _ewelink._tcp")
check("udp, lower-cased, .local. dropped", {s("_MIIO._udp.local.")}, "_miio._udp")
check("duplicates dropped", {s("_hap._tcp _hap._tcp")}, "_hap._tcp")
check("empty is empty (caller refuses it)", {s("  ")}, "")
check("no leading underscore", {s("ewelink._tcp")}, nil, "ewelink._tcp")
check("wrong protocol", {s("_x._sctp")}, nil, "_x._sctp")
check("shell characters", {s("_x._tcp;reboot")}, nil, "_x._tcp;reboot")
check("a dot inside the name", {s("_a.b._tcp")}, nil, "_a.b._tcp")
local many = {}; for i = 1, 25 do many[i] = "_s" .. i .. "._tcp" end
check("more than 24", {s(table.concat(many, " "))}, nil, "more than 24 services")
if fails > 0 then os.exit(1) end
print("discovery settings tests passed")
