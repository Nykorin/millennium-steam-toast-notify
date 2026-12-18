local logger     = require("logger")
local millennium = require("millennium")
local utils      = require("utils")

-- Icons downloaded for notifications (avatars, game art). Not under XDG_RUNTIME_DIR:
-- inside Steam's runtime container that is a private tmpfs the notification daemon
-- can't see, while the home directory is shared with the host.
local ICON_DIR = (utils.getenv("XDG_CACHE_HOME") or ((utils.getenv("HOME") or "/tmp") .. "/.cache"))
    .. "/steam-toast-notify"

local function shell_quote(s)
    return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function exists(path)
    if io and io.open then
        local f = io.open(path, "rb")
        if f then f:close() return true end
        return false
    end
    local _, status = utils.exec("test -e " .. "'" .. path .. "'")
    return status == 0
end

-- Millennium runs plugin backends inside Steam's runtime container (pressure-vessel),
-- which has neither notify-send nor curl. The host's /usr is mounted at /run/host/usr,
-- so run the host's programs through the host's own dynamic loader and libraries.
local HOST_LD = "/run/host/usr/lib/ld-linux-x86-64.so.2"

local function tool(name)
    for _, dir in ipairs({ "/usr/bin/", "/bin/" }) do
        if exists(dir .. name) then
            return dir .. name
        end
    end
    if exists(HOST_LD) and exists("/run/host/usr/bin/" .. name) then
        return "LD_LIBRARY_PATH= " .. HOST_LD .. " --library-path /run/host/usr/lib /run/host/usr/bin/" .. name
    end
    return name
end

local NOTIFY_SEND = tool("notify-send")

local LOG_FILE = ICON_DIR .. "/plugin.log"

-- Millennium keeps plugin logs in memory (its Logs page); also keep a file for debugging.
local function trace(msg)
    pcall(function()
        utils.exec("mkdir -p " .. shell_quote(ICON_DIR))
        local stamp = os and os.date and os.date("%Y-%m-%d %H:%M:%S") or ""
        utils.append_file(LOG_FILE, stamp .. " " .. msg .. "\n")
    end)
end

-- A file name for an icon: a simple hash of its URL, so repeats reuse the file.
local function icon_file(url, ext)
    local h = 5381
    for i = 1, #url do
        h = (h * 33 + url:byte(i)) % 4294967296
    end
    return string.format("%s/%08x.%s", ICON_DIR, h, ext)
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local B64_VALUE = {}
for i = 1, #B64 do
    B64_VALUE[B64:byte(i)] = i - 1
end

local function base64_decode(data)
    local out, acc, nbits = {}, 0, 0
    for i = 1, #data do
        local v = B64_VALUE[data:byte(i)]
        if v then
            acc = acc * 64 + v
            nbits = nbits + 6
            if nbits >= 8 then
                nbits = nbits - 8
                local byte = math.floor(acc / 2 ^ nbits)
                out[#out + 1] = string.char(byte)
                acc = acc - byte * 2 ^ nbits
            end
        end
    end
    return table.concat(out)
end

local function write_binary(path, bytes)
    if io and io.open then
        local f = io.open(path, "wb")
        if not f then return false end
        f:write(bytes)
        f:close()
        return true
    end
    return utils.write_file(path, bytes) ~= false
end

-- Steam serves most toast images from https://steamloopback.host, which only Steam
-- can reach, so the frontend fetches the image and passes its bytes as base64.
local function save_icon(url, data_b64, ext)
    if type(data_b64) ~= "string" or data_b64 == "" then
        return nil
    end
    ext = (type(ext) == "string" and ext:match("^%w+$")) and ext or "png"
    local path = icon_file(url or data_b64:sub(1, 256), ext)
    if exists(path) then
        return path
    end
    utils.exec("mkdir -p " .. shell_quote(ICON_DIR))
    if write_binary(path, base64_decode(data_b64)) and exists(path) then
        return path
    end
    trace("could not write icon " .. path)
    return nil
end

---@ffi
--- Show a Steam toast as a desktop notification.
---@param summary string
---@param body string
---@param icon_url string
---@param icon_b64 string
---@param icon_ext string
---@param icon_name string
---@return boolean
function notify(summary, body, icon_url, icon_b64, icon_ext, icon_name)
    -- The toast's own picture first, then a themed icon the frontend picked, then Steam's.
    local icon = save_icon(icon_url, icon_b64, icon_ext)
        or ((type(icon_name) == "string" and icon_name:match("^[%w%-%.]+$")) and icon_name)
        or "steam"
    local cmd = string.format(
        "%s --app-name=Steam --icon=%s --hint=string:desktop-entry:steam -- %s %s 2>&1",
        NOTIFY_SEND, shell_quote(icon), shell_quote(summary), shell_quote(body or ""))
    local out, status = utils.exec(cmd)
    trace(string.format("notify %q / %q icon %s (from %s) -> status %s %s",
        summary, body or "", icon, tostring(icon_url), tostring(status), tostring(out)))
    if status ~= 0 then
        logger:error("notify-send failed (" .. tostring(status) .. "): " .. tostring(out))
        return false
    end
    return true
end

---@ffi
--- Log a line from the frontend into Steam's console log.
---@param msg string
---@return boolean
function log(msg)
    logger:info(msg)
    trace(msg)
    return true
end

-- Steam's desktop toast loop shows each new toast with
--   for(let e of s)e.m_popup.SteamClient.Window.ShowWindow(),D8.PlayNotificationSound(e.m_notification)
-- Ask the frontend first; it returns true when it has taken the toast over, and
-- Steam shows its own popup otherwise (other toasts, or the plugin not loaded).
local function get_patches()
    return {
        {
            find = [[for\(let \w+ of \w+\)\w+\.m_popup\.SteamClient\.Window\.ShowWindow\(\),\w+\.PlayNotificationSound\(\w+\.m_notification\)]],
            file = [[chunk~[0-9a-f]+\.js]],
            transforms = {
                {
                    match = [[for\(let (\w+) of (\w+)\)(\w+)\.m_popup\.SteamClient\.Window\.ShowWindow\(\),(\w+)\.PlayNotificationSound\((\w+)\.m_notification\)]],
                    replace = [[for(let \1 of \2)(#{{self}}?.onSteamToast?.(\3))||(\3.m_popup.SteamClient.Window.ShowWindow(),\4.PlayNotificationSound(\5.m_notification))]],
                }
            }
        }
    }
end

local function on_load()
    logger:info("steam-toast-notify loaded (Millennium " .. millennium.version() .. "), notify-send: "
        .. NOTIFY_SEND)
    trace("loaded, notify-send: " .. NOTIFY_SEND)
    millennium.ready()
end

return {
    on_load = on_load,
    patches = get_patches()
}
