local addon = WeirdLoot

-- ---------------------------------------------------------------------------
-- Version notifier (DBM's mechanism)
--
-- Peers announce their build on the addon channel; a client that hears one it is behind prints a
-- line telling the player to update. That is the whole job. Nothing else in the addon reads the
-- result, and no decision anywhere gates on it.
--
-- Deliberately standalone: its own message prefix and its own event frame, sharing nothing with
-- WeirdComm or WeirdSync. A fault here cannot disturb the session mirror or a live roll, and the
-- notifier keeps working even when sync is down (which is exactly when a stale client shows up).
--
-- Two numbers ride the wire, both read from the toc:
--   Version        the build the sender runs. Bumped freely, cosmetic releases included.
--   X-MinVersion   the build the sender says everyone needs. Bumped only when an update matters.
--
-- A receiver nags when its OWN version is below the sender's X-MinVersion. Hearing a newer Version
-- on its own says nothing. That split is the point: "there is a newer build" and "go and update"
-- become separate statements, so a UI-only release does not tell the raid to go and update while a
-- wire-format change still can. Raise X-MinVersion in the toc to turn the nag on for everyone below it.
-- ---------------------------------------------------------------------------

local PREFIX       = "WLVER"  -- distinct from addon.prefix ("WeirdLoot"), which WeirdComm owns
local CHECK_PREFIX = "WLVC"   -- /wl ver; never WLVER, whose parser in older clients reads any "a:b" as version:min
local SEND_DELAY   = 5        -- seconds after a trigger before announcing
local MIN_INTERVAL = 60       -- floor between announcements

-- SEND_DELAY does double duty. Roster events arrive in bursts as a raid forms, so it coalesces them
-- into one send; and at login the guild roster is not populated yet, so announcing immediately would
-- skip the GUILD channel.

addon.minVersion = (GetAddOnMetadata and GetAddOnMetadata(addon.name, "X-MinVersion")) or addon.version

-- warned: nag once per session. lastSend/pending/elapsed: the coalescing send timer below.
addon.versionNag = { warned = false, lastSend = nil, pending = false, elapsed = 0 }

-- "1.4.10" is NEWER than "1.4.9", which a plain string compare gets backwards, so compare the dotted
-- parts numerically. A missing trailing part counts as 0, making "1.4" equal to "1.4.0". A
-- non-numeric part (the "dev" fallback when metadata is absent) sorts below every real build, so a
-- dev client is never treated as up to date.
local function versionParts(value)
    local out = {}
    for piece in tostring(value or ""):gmatch("[^.]+") do
        out[#out + 1] = tonumber(piece) or -1
    end
    return out
end

-- -1 when a is older than b, 1 when newer, 0 when equal.
function addon:CompareVersions(a, b)
    local pa, pb = versionParts(a), versionParts(b)
    local n = math.max(#pa, #pb)
    for i = 1, n do
        local x, y = pa[i] or 0, pb[i] or 0
        if x ~= y then
            return x < y and -1 or 1
        end
    end
    return 0
end

-- Guild as well as raid, as DBM does: a raider finds out while they can still go and fix it, rather
-- than at the pull.
local function announceChannels()
    local out = {}
    if IsInGuild and IsInGuild() then
        out[#out + 1] = "GUILD"
    end
    if GetNumRaidMembers and GetNumRaidMembers() > 0 then
        out[#out + 1] = "RAID"
    elseif GetNumPartyMembers and GetNumPartyMembers() > 0 then
        out[#out + 1] = "PARTY"
    end
    return out
end

function addon:BroadcastVersion()
    if not SendAddonMessage then return end
    -- Gated like every other send path: a character switched off produces no addon traffic.
    if self:IsDisabled() then return end

    local now = (GetTime and GetTime()) or 0
    if self.versionNag.lastSend and now - self.versionNag.lastSend < MIN_INTERVAL then return end

    local channels = announceChannels()
    if #channels == 0 then return end

    self.versionNag.lastSend = now
    local message = tostring(self.version) .. ":" .. tostring(self.minVersion)
    for _, distribution in ipairs(channels) do
        SendAddonMessage(PREFIX, message, distribution)
    end
end

function addon:OnVersionMessage(message, sender)
    if type(message) ~= "string" then return end
    if sender and self.util and self.util:IsSelfName(sender) then return end

    local _, theirMin = message:match("^([^:]*):([^:]*)$")
    if not theirMin or theirMin == "" then return end

    -- Once per session, like DBM. Every peer in a 25 man announces, and without this the player gets
    -- one line per announcement.
    if self.versionNag.warned then return end
    if self:CompareVersions(self.version, theirMin) >= 0 then return end

    self.versionNag.warned = true
    self:Print(string.format(
        "|cffff4040Your WeirdLoot is out of date.|r You are on %s; the raid needs %s or newer.",
        tostring(self.version), tostring(theirMin)))
end

local versionFrame = CreateFrame("Frame")
versionFrame:RegisterEvent("CHAT_MSG_ADDON")
versionFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
versionFrame:RegisterEvent("RAID_ROSTER_UPDATE")
versionFrame:RegisterEvent("PARTY_MEMBERS_CHANGED")

versionFrame:SetScript("OnEvent", function(_, event, arg1, arg2, arg3, arg4)
    if event == "CHAT_MSG_ADDON" then
        if arg1 == CHECK_PREFIX then
            addon:OnVersionCheckMessage(arg2, arg4)
        elseif arg1 == PREFIX then
            addon:OnVersionMessage(arg2, arg4)
        end
        return
    end
    addon.versionNag.pending = true
    addon.versionNag.elapsed = 0
end)

versionFrame:SetScript("OnUpdate", function(_, dt)
    local state = addon.versionNag
    if not state.pending then return end
    state.elapsed = state.elapsed + (dt or 0)
    if state.elapsed < SEND_DELAY then return end
    state.pending = false
    state.elapsed = 0
    addon:BroadcastVersion()
end)

addon.versionFrame = versionFrame

-- ---------------------------------------------------------------------------
-- Version check: /wl ver, ver2, ver3 (DBM's /dbm ver)
--
-- The asker sends one query to the group; every client whispers back its version, X-MinVersion and
-- session epoch. After REPLY_WINDOW the asker prints only what differs. Version is judged against the
-- newest build that answered, and is red below the highest X-MinVersion. Session is judged against the
-- loot master's, because the loot master's epoch is the one sync follows. ver2 also whispers each
-- mismatched player what to do; ver3 names them in group chat instead. A player behind on version is
-- only told to update: the update brings them a fresh session.
--
-- Same standalone stance as the notifier above, for the same reason: the check is most needed when
-- sync is broken. A client older than this feature ignores the prefix and lands under "No reply".
-- ---------------------------------------------------------------------------

local util = addon.util
local REPLY_WINDOW = 3
local WHISPER_GAP  = 3     -- spaced, so even a 40-player raid is told in about two minutes
local CHAT_LIMIT   = 255   -- the server drops longer chat lines
local RED, YELLOW, GREEN, GREY = "|cffff4040", "|cffffd100", "|cff40ff40", "|cff9d9d9d"

-- pending: the check awaiting replies. whispers: ver2's queue, sent WHISPER_GAP apart.
addon.versionCheck = { pending = nil, whispers = {}, nextWhisper = 0 }

local function colorName(name, className)
    return util:GetClassColorCode(className) .. tostring(name) .. "|r"
end

-- The epoch this client follows, or "" with no active session. A cleared session keeps its id, so
-- the id alone would report a session that is over.
function addon:VersionCheckEpoch()
    local s = self:GetCurrentSession()
    return (s and s.active and s.id) and tostring(s.id) or ""
end

local function groupChannel()
    if ((GetNumRaidMembers and GetNumRaidMembers()) or 0) > 0 then return "RAID" end
    if ((GetNumPartyMembers and GetNumPartyMembers()) or 0) > 0 then return "PARTY" end
    return nil
end

-- Everyone in the group, once each, with the localized class name the color helper takes.
function addon:GetVersionCheckMembers()
    local members, seen = {}, {}
    local function add(name, className)
        if not name or name == "" or name == UNKNOWN then return end
        local key = util:NormalizeKey(name)
        if seen[key] then return end
        seen[key] = true
        members[#members + 1] = { name = name, className = className }
    end
    local raid = (GetNumRaidMembers and GetNumRaidMembers()) or 0
    if raid > 0 then
        for i = 1, raid do
            local name, _, _, _, className = GetRaidRosterInfo(i)
            add(name, className)
        end
    else
        add(util:GetPlayerName("player"), (UnitClass("player")))
        for i = 1, ((GetNumPartyMembers and GetNumPartyMembers()) or 0) do
            add(UnitName("party" .. i), (UnitClass("party" .. i)))
        end
    end
    return members
end

-- mode 1 prints, 2 also whispers, 3 also posts to group chat.
function addon:RunVersionCheck(mode)
    if self:IsDisabled() then
        self:Print("WeirdLoot is switched off on this character.")
        return
    end
    if self.versionCheck.pending then
        self:Print("A version check is already running.")
        return
    end
    local channel = groupChannel()
    if not channel then
        self:Print("You are not in a group.")
        return
    end
    local id = tostring(math.floor(GetTime() * 1000))
    self.versionCheck.pending = {
        id = id, mode = mode, deadline = GetTime() + REPLY_WINDOW,
        replies = { [util:NormalizeKey(util:GetPlayerName("player"))] =
            { version = tostring(self.version), minVersion = tostring(self.minVersion), epoch = self:VersionCheckEpoch() } },
    }
    SendAddonMessage(CHECK_PREFIX, "Q:" .. id, channel)
    self.versionCheckFrame:Show()
end

-- Q:<id> asks; R:<id>:<version>:<minVersion>:<epoch> answers the asker alone.
function addon:OnVersionCheckMessage(message, sender)
    if type(message) ~= "string" or not sender or util:IsSelfName(sender) then return end
    local id = message:match("^Q:(.+)$")
    if id then
        -- Gated like every other send path: a character switched off produces no addon traffic.
        if self:IsDisabled() then return end
        SendAddonMessage(CHECK_PREFIX, string.format("R:%s:%s:%s:%s", id, tostring(self.version),
            tostring(self.minVersion), self:VersionCheckEpoch()), "WHISPER", sender)
        return
    end
    local rid, version, minVersion, epoch = message:match("^R:([^:]*):([^:]*):([^:]*):([^:]*)$")
    local pending = self.versionCheck.pending
    if not rid or not pending or rid ~= pending.id then return end
    pending.replies[util:NormalizeKey(sender)] = { version = version, minVersion = minVersion, epoch = epoch }
end

-- Pure: who differs, and how. replies is keyed by NormalizeKey(name).
function addon:BuildVersionReport(members, replies, lootMaster)
    local report = { lootMaster = lootMaster, rows = {}, noReply = {}, total = #members, replied = 0 }
    for _, r in pairs(replies) do
        if not report.newest or self:CompareVersions(r.version, report.newest) > 0 then report.newest = r.version end
        if r.minVersion ~= "" and (not report.required or self:CompareVersions(r.minVersion, report.required) > 0) then
            report.required = r.minVersion
        end
    end
    local lmReply = lootMaster and lootMaster ~= "" and replies[util:NormalizeKey(lootMaster)] or nil
    report.lmEpoch = lmReply and lmReply.epoch
    for _, m in ipairs(members) do
        local key = util:NormalizeKey(m.name)
        if lootMaster and key == util:NormalizeKey(lootMaster) then report.lootMasterClass = m.className end
        local r = replies[key]
        if not r then
            report.noReply[#report.noReply + 1] = m
        else
            report.replied = report.replied + 1
            local row = { name = m.name, className = m.className, version = r.version, epoch = r.epoch }
            if report.required and self:CompareVersions(r.version, report.required) < 0 then
                row.versionState = "below"
            elseif self:CompareVersions(r.version, report.newest) < 0 then
                row.versionState = "old"
            end
            -- No loot master, or one who did not answer: nothing to judge sessions against.
            if lmReply and r ~= lmReply then
                if lmReply.epoch == "" then
                    if r.epoch ~= "" then row.sessionState = "orphan" end
                elseif r.epoch == "" then
                    row.sessionState = "none"
                elseif r.epoch ~= lmReply.epoch then
                    row.sessionState = "other"
                end
            end
            if row.versionState or row.sessionState then report.rows[#report.rows + 1] = row end
        end
    end
    return report
end

-- The chat lines; the first is printed with the WeirdLoot prefix.
function addon:FormatVersionReport(report)
    local head
    if not report.lootMaster or report.lootMaster == "" then
        head = "No loot master, sessions not checked."
    else
        local lm = "Loot master " .. colorName(report.lootMaster, report.lootMasterClass)
        if not report.lmEpoch then
            head = lm .. " did not reply, sessions not checked."
        elseif report.lmEpoch == "" then
            head = lm .. ", no session running."
        else
            head = lm .. ", session " .. report.lmEpoch .. "."
        end
    end
    local count = report.replied .. "/" .. report.total
    if #report.rows == 0 and #report.noReply == 0 then
        head = head .. " " .. GREEN .. "All match (" .. count .. ").|r"
    end
    local lines = { head }
    for _, row in ipairs(report.rows) do
        local parts = {}
        if row.versionState == "below" then
            parts[#parts + 1] = RED .. "v" .. row.version .. " (below required " .. report.required .. ")|r"
        elseif row.versionState == "old" then
            parts[#parts + 1] = YELLOW .. "v" .. row.version .. "|r"
        end
        if row.sessionState == "other" then
            parts[#parts + 1] = RED .. "session " .. row.epoch .. "|r"
        elseif row.sessionState == "none" then
            parts[#parts + 1] = RED .. "no session|r"
        elseif row.sessionState == "orphan" then
            parts[#parts + 1] = RED .. "session " .. row.epoch .. "|r " .. GREY .. "(loot master has none)|r"
        end
        lines[#lines + 1] = "   " .. colorName(row.name, row.className) .. ": " .. table.concat(parts, ", ")
    end
    if #report.noReply > 0 then
        local names = {}
        for _, m in ipairs(report.noReply) do names[#names + 1] = colorName(m.name, m.className) end
        lines[#lines + 1] = YELLOW .. "No reply (" .. count .. "):|r " .. table.concat(names, ", ")
    end
    return lines
end

-- ver2's whisper for one mismatched row. Version wins over session: updating brings a fresh session.
function addon:VersionWhisperText(row, report)
    if row.versionState == "below" then
        return string.format("Your WeirdLoot is out of date (%s, the raid needs %s or newer). Please update it and restart the game.",
            row.version, report.required)
    elseif row.versionState == "old" then
        return string.format("Your WeirdLoot is out of date (%s, the raid is on %s). Please update it and restart the game.",
            row.version, report.newest)
    elseif row.sessionState == "other" then
        return string.format("Your loot session does not match the loot master's (%s, %s is on %s). Please /reload.",
            row.epoch, report.lootMaster, report.lmEpoch)
    elseif row.sessionState == "none" then
        return string.format("You have no loot session, but %s is running session %s. Please /reload.",
            report.lootMaster, report.lmEpoch)
    elseif row.sessionState == "orphan" then
        return string.format("You still hold loot session %s, but %s has no session running. Please /reload.",
            row.epoch, report.lootMaster)
    end
end

-- ver3's group chat lines: plain names (the server drops a message carrying a colour code that is not
-- part of a link), anyone told to update left off the /reload line, split to fit CHAT_LIMIT.
function addon:VersionChatLines(report)
    local update, reload = {}, {}
    for _, row in ipairs(report.rows) do
        if not util:IsSelfName(row.name) then
            if row.versionState then
                update[#update + 1] = row.name
            elseif row.sessionState then
                reload[#reload + 1] = row.name
            end
        end
    end
    local out = {}
    local function add(label, names)
        if #names == 0 then return end
        local head = "[WeirdLoot] " .. label
        local line = head .. names[1]
        for i = 2, #names do
            if #line + 2 + #names[i] > CHAT_LIMIT then
                out[#out + 1] = line
                line = head .. names[i]
            else
                line = line .. ", " .. names[i]
            end
        end
        out[#out + 1] = line
    end
    add("Out of date, please update: ", update)
    add("Loot session mismatch, please /reload: ", reload)
    return out
end

function addon:FinishVersionCheck()
    local pending = self.versionCheck.pending
    self.versionCheck.pending = nil
    if not pending then return end
    local report = self:BuildVersionReport(self:GetVersionCheckMembers(), pending.replies, self:GetLootMasterName())
    local lines = self:FormatVersionReport(report)
    self:Print(lines[1])
    for i = 2, #lines do DEFAULT_CHAT_FRAME:AddMessage(lines[i]) end

    if pending.mode == 2 then
        local told = {}
        for _, row in ipairs(report.rows) do
            if not util:IsSelfName(row.name) then
                local queue = self.versionCheck.whispers
                queue[#queue + 1] = { target = row.name, text = self:VersionWhisperText(row, report) }
                told[#told + 1] = colorName(row.name, row.className)
            end
        end
        if #told > 0 then
            self:Print(string.format("Whispering %s, %d seconds apart.", table.concat(told, ", "), WHISPER_GAP))
            self.versionCheckFrame:Show()
        end
    elseif pending.mode == 3 then
        local channel = groupChannel()
        if channel then
            for _, line in ipairs(self:VersionChatLines(report)) do
                local ctl = ChatThrottleLib
                if ctl then
                    ctl:SendChatMessage("ALERT", "WeirdLoot", line, channel)
                else
                    SendChatMessage(line, channel)
                end
            end
        end
    end
end

-- Drives the reply window and ver2's spaced whispers; hidden while idle.
local checkFrame = CreateFrame("Frame")
checkFrame:Hide()
checkFrame:SetScript("OnUpdate", function(frame)
    local state, now = addon.versionCheck, GetTime()
    if state.pending and now >= state.pending.deadline then addon:FinishVersionCheck() end
    if addon:IsDisabled() then state.whispers = {} end
    if #state.whispers > 0 and now >= state.nextWhisper then
        local w = table.remove(state.whispers, 1)
        util:WhisperChat(w.target, w.text)
        state.nextWhisper = now + WHISPER_GAP
    end
    if not state.pending and #state.whispers == 0 then frame:Hide() end
end)
addon.versionCheckFrame = checkFrame
