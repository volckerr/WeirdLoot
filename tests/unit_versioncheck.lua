-- Version check battery (/wl ver, ver2, ver3 in Core/VersionNag.lua).
--
-- The check only reports what differs: version against the newest build that answered (red below the
-- highest X-MinVersion), session against the loot master's. ver2 whispers each mismatched player one
-- instruction, version winning over session; ver3 names them in group chat with plain names.

local F = dofile("tests/_framework.lua").get()
local H = F
F.beginSuite("version check battery")

-- Lua-pattern match (the framework's matches() is plain substring).
local function like(s, pat, label) H.check(type(s) == "string" and s:find(pat) ~= nil, label) end

local function strip(s) return (s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) end

local function rep(version, minVersion, epoch) return { version = version, minVersion = minVersion, epoch = epoch } end

-- A raid where every kind of mismatch shows up once.
local function mismatchRaid(w)
    local util = w.addon.util
    local k = function(n) return util:NormalizeKey(n) end
    local members = {
        { name = "Lootboss", className = "Death Knight" },
        { name = "Belowmin", className = "Shaman" },
        { name = "Bothwrong", className = "Paladin" },
        { name = "Driftsess", className = "Mage" },
        { name = "Nosess", className = "Rogue" },
        { name = "Uptodate", className = "Priest" },
        { name = "Silent", className = "Hunter" },
    }
    local replies = {
        [k("Lootboss")] = rep("1.5.5", "1.5.4", "412"),
        [k("Belowmin")] = rep("1.5.3", "1.5.3", "412"),
        [k("Bothwrong")] = rep("1.5.4", "1.5.4", "409"),
        [k("Driftsess")] = rep("1.5.5", "1.5.4", "409"),
        [k("Nosess")] = rep("1.5.5", "1.5.4", ""),
        [k("Uptodate")] = rep("1.5.5", "1.5.4", "412"),
    }
    return members, replies
end

local function rowFor(report, name)
    for _, r in ipairs(report.rows) do if r.name == name then return r end end
end

H.test("report: version against the newest build, red below the highest X-MinVersion", function()
    local w = H.makeWorld("Uptodate", false)
    local members, replies = mismatchRaid(w)
    local report = w.addon:BuildVersionReport(members, replies, "Lootboss")
    H.eq(report.newest, "1.5.5", "newest build that answered")
    H.eq(report.required, "1.5.4", "highest X-MinVersion that answered")
    H.eq(rowFor(report, "Belowmin").versionState, "below", "1.5.3 is below the required 1.5.4")
    H.eq(rowFor(report, "Bothwrong").versionState, "old", "1.5.4 meets the minimum but is behind the newest")
    H.nil_(rowFor(report, "Uptodate"), "a matching player is not listed")
    H.nil_(rowFor(report, "Lootboss"), "the loot master on the newest build is not listed")
end)

H.test("report: session against the loot master's epoch", function()
    local w = H.makeWorld("Uptodate", false)
    local members, replies = mismatchRaid(w)
    local report = w.addon:BuildVersionReport(members, replies, "Lootboss")
    H.eq(report.lmEpoch, "412", "the loot master's session")
    H.eq(rowFor(report, "Bothwrong").sessionState, "other", "an older session is a mismatch")
    H.eq(rowFor(report, "Driftsess").sessionState, "other", "a session-only mismatch is listed")
    H.eq(rowFor(report, "Nosess").sessionState, "none", "no session while the loot master runs one")
    H.nil_(rowFor(report, "Belowmin").sessionState, "the same session is not a mismatch")
    H.eq(#report.noReply, 1, "one member did not answer")
    H.eq(report.noReply[1].name, "Silent", "the silent member is under No reply")
    H.eq(report.replied, 6, "six of seven replied")
    H.eq(report.total, 7, "seven in the group")
end)

H.test("report: a stale session is flagged when the loot master has none", function()
    local w = H.makeWorld("Uptodate", false)
    local k = function(n) return w.addon.util:NormalizeKey(n) end
    local members = { { name = "Lootboss" }, { name = "Leftover" }, { name = "Clean" } }
    local replies = {
        [k("Lootboss")] = rep("1.5.5", "1.5.5", ""),
        [k("Leftover")] = rep("1.5.5", "1.5.5", "409"),
        [k("Clean")] = rep("1.5.5", "1.5.5", ""),
    }
    local report = w.addon:BuildVersionReport(members, replies, "Lootboss")
    H.eq(rowFor(report, "Leftover").sessionState, "orphan", "holding a session the loot master does not run")
    H.nil_(rowFor(report, "Clean"), "no session on either side matches")
    like(strip(w.addon:FormatVersionReport(report)[1]), "no session running", "the head says so")
end)

H.test("report: no loot master, or a silent one, leaves sessions unjudged", function()
    local w = H.makeWorld("Uptodate", false)
    local members, replies = mismatchRaid(w)
    local none = w.addon:BuildVersionReport(members, replies, nil)
    H.nil_(rowFor(none, "Driftsess"), "no loot master: a session-only difference is not listed")
    H.eq(rowFor(none, "Belowmin").versionState, "below", "versions are still checked")
    like(strip(w.addon:FormatVersionReport(none)[1]), "No loot master, sessions not checked", "head")

    replies[w.addon.util:NormalizeKey("Lootboss")] = nil
    local silent = w.addon:BuildVersionReport(members, replies, "Lootboss")
    H.nil_(rowFor(silent, "Nosess"), "a silent loot master: sessions are not judged")
    like(strip(w.addon:FormatVersionReport(silent)[1]), "Lootboss did not reply", "head")
end)

H.test("format: one line when everything matches", function()
    local w = H.makeWorld("Uptodate", false)
    local k = function(n) return w.addon.util:NormalizeKey(n) end
    local members = { { name = "Lootboss", className = "Death Knight" }, { name = "Uptodate" } }
    local replies = { [k("Lootboss")] = rep("1.5.5", "1.5.5", "412"), [k("Uptodate")] = rep("1.5.5", "1.5.5", "412") }
    local lines = w.addon:FormatVersionReport(w.addon:BuildVersionReport(members, replies, "Lootboss"))
    H.eq(#lines, 1, "a single line")
    H.eq(strip(lines[1]), "Loot master Lootboss, session 412. All match (2/2).", "names the loot master, session and count")
end)

H.test("format: mismatch rows, session problems in red, then the reply count", function()
    local w = H.makeWorld("Uptodate", false)
    local members, replies = mismatchRaid(w)
    local lines = w.addon:FormatVersionReport(w.addon:BuildVersionReport(members, replies, "Lootboss"))
    H.eq(strip(lines[1]), "Loot master Lootboss, session 412.", "head without the All match tail")
    local byName = {}
    for i = 2, #lines do
        local plain = strip(lines[i])
        local name = plain:match("^%s*(%a+):")
        if name then byName[name] = lines[i] end
    end
    H.eq(strip(byName.Belowmin), "   Belowmin: v1.5.3 (below required 1.5.4)", "below the minimum")
    like(byName.Belowmin, "|cffff4040v1.5.3", "below the minimum is red")
    H.eq(strip(byName.Bothwrong), "   Bothwrong: v1.5.4, session 409", "both problems on one line")
    like(byName.Bothwrong, "|cffffd100v1.5.4", "behind the newest is yellow")
    like(byName.Bothwrong, "|cffff4040session 409", "a session mismatch is red")
    like(byName.Nosess, "|cffff4040no session", "no session is red")
    H.eq(strip(lines[#lines]), "No reply (6/7): Silent", "the count rides on the No reply line")
end)

H.test("whisper: version wins over session, session-only gets /reload", function()
    local w = H.makeWorld("Uptodate", false)
    local members, replies = mismatchRaid(w)
    local report = w.addon:BuildVersionReport(members, replies, "Lootboss")
    local both = w.addon:VersionWhisperText(rowFor(report, "Bothwrong"), report)
    like(both, "out of date %(1%.5%.4, the raid is on 1%.5%.5%)", "names their build and the newest")
    H.check(not both:find("/reload", 1, true), "an out-of-date player is not also told to /reload")
    H.check(not both:find("session", 1, true), "nor told about their session")
    like(w.addon:VersionWhisperText(rowFor(report, "Belowmin"), report), "needs 1%.5%.4 or newer", "below min")
    like(w.addon:VersionWhisperText(rowFor(report, "Driftsess"), report), "409, Lootboss is on 412%)%. Please /reload", "session")
    like(w.addon:VersionWhisperText(rowFor(report, "Nosess"), report), "no loot session, but Lootboss is running session 412", "none")
    for _, row in ipairs(report.rows) do
        H.check(#("[WeirdLoot] " .. w.addon:VersionWhisperText(row, report)) <= 255, "whisper fits a chat line: " .. row.name)
    end
end)

H.test("chat lines: plain names, updaters off the /reload line, self left out", function()
    local w = H.makeWorld("Driftsess", false)
    local members, replies = mismatchRaid(w)
    local lines = w.addon:VersionChatLines(w.addon:BuildVersionReport(members, replies, "Lootboss"))
    H.eq(#lines, 2, "one line per problem")
    H.eq(lines[1], "[WeirdLoot] Out of date, please update: Belowmin, Bothwrong", "update line")
    H.eq(lines[2], "[WeirdLoot] Loot session mismatch, please /reload: Nosess", "reload line without Bothwrong or self")
    for _, l in ipairs(lines) do H.check(not l:find("|", 1, true), "no colour codes: the server drops them") end
end)

H.test("chat lines: a long list splits under 255 characters", function()
    local w = H.makeWorld("Asker", false)
    local k = function(n) return w.addon.util:NormalizeKey(n) end
    local members, replies = { { name = "Lootboss" } }, { [k("Lootboss")] = rep("1.5.5", "1.5.5", "412") }
    for i = 1, 39 do
        local name = "Raiderlongname" .. string.char(96 + (i % 26) + 1) .. i
        members[#members + 1] = { name = name }
        replies[k(name)] = rep("1.5.4", "1.5.4", "412")
    end
    local lines = w.addon:VersionChatLines(w.addon:BuildVersionReport(members, replies, "Lootboss"))
    H.check(#lines >= 2, "split over more than one line")
    local named = 0
    for _, l in ipairs(lines) do
        H.check(#l <= 255, "each line fits the chat limit")
        like(l, "^%[WeirdLoot%] Out of date, please update: ", "each line repeats the label")
        for _ in l:gmatch("Raiderlongname") do named = named + 1 end
    end
    H.eq(named, 39, "every name lands on exactly one line")
end)

-- ---- end to end: query, whispered replies, report, spaced whispers ----

local function wireClients(worlds)
    local addonMsgs, chat = {}, {}
    for _, w in ipairs(worlds) do
        w.env.SendAddonMessage = function(prefix, msg, dist, target)
            addonMsgs[#addonMsgs + 1] = { prefix = prefix, msg = msg, dist = dist, target = target, from = w.player }
        end
        w.env.ChatThrottleLib = { SendChatMessage = function(_, _, _, text, chatType, _, target)
            chat[#chat + 1] = { text = text, chatType = chatType, target = target, from = w.player, at = F.CLOCK }
        end }
        w.printed = {}
        w.addon.Print = function(_, m) w.printed[#w.printed + 1] = m end
        w.env.DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) w.printed[#w.printed + 1] = m end }
    end
    -- Deliver queued addon messages until none are left (a query begets replies).
    local function deliver()
        while #addonMsgs > 0 do
            local m = table.remove(addonMsgs, 1)
            for _, w in ipairs(worlds) do
                if m.dist ~= "WHISPER" or m.target == w.player then
                    w.addon.versionFrame.__scripts.OnEvent(w.addon.versionFrame, "CHAT_MSG_ADDON", m.prefix, m.msg, m.dist, m.from)
                end
            end
        end
    end
    return addonMsgs, chat, deliver
end

local function raid(worlds, classes)
    for _, w in ipairs(worlds) do
        w.env.GetNumRaidMembers = function() return #worlds end
        w.env.GetRaidRosterInfo = function(i)
            local o = worlds[i]
            if o then return o.player, 0, 1, 80, classes[o.player] end
        end
        w.addon.roster.lootMasterName = worlds[1].player
    end
end

local function setSession(w, id)
    w.addon.session.active = id ~= nil
    w.addon.session.id = id
end

H.test("end to end: the asker hears every client and prints only the differences", function()
    local lm, asker, drift = H.makeWorld("Lootboss", true), H.makeWorld("Asker", false), H.makeWorld("Driftsess", false)
    local worlds = { lm, asker, drift }
    raid(worlds, { Lootboss = "Death Knight", Asker = "Warrior", Driftsess = "Mage" })
    setSession(lm, 412); setSession(asker, 412); setSession(drift, 409)
    local _, _, deliver = wireClients(worlds)

    asker.addon:RunVersionCheck(1)
    deliver()
    H.eq(#asker.printed, 0, "nothing prints before the reply window closes")
    F.advanceClock(3)
    H.pump(asker, 0.1)
    H.eq(strip(asker.printed[1]), "Loot master Lootboss, session 412.", "head")
    H.eq(strip(asker.printed[2]), "   Driftsess: session 409", "only the drifted client is listed")
    H.eq(#asker.printed, 2, "no No reply line: all three answered")
    H.nil_(asker.addon.versionCheck.pending, "the check is finished")
end)

H.test("end to end: ver2 whispers each mismatched player, 3 seconds apart", function()
    local lm, a, b, asker = H.makeWorld("Lootboss", true), H.makeWorld("Drifta", false), H.makeWorld("Driftb", false), H.makeWorld("Asker", false)
    local worlds = { lm, a, b, asker }
    raid(worlds, {})
    setSession(lm, 412); setSession(a, 409); setSession(b, nil); setSession(asker, 412)
    local _, chat, deliver = wireClients(worlds)

    asker.addon:RunVersionCheck(2)
    deliver()
    F.advanceClock(3)
    H.pump(asker, 0.1)
    local whispers = function()
        local n = 0
        for _, c in ipairs(chat) do if c.chatType == "WHISPER" then n = n + 1 end end
        return n
    end
    H.eq(whispers(), 1, "the first whisper goes out at once")
    H.pump(asker, 0.1)
    H.eq(whispers(), 1, "the second waits for the gap")
    F.advanceClock(3)
    H.pump(asker, 0.1)
    H.eq(whispers(), 2, "the second goes out 3 seconds later")
    H.eq(chat[1].target, "Drifta", "whispered the drifted session")
    like(chat[1].text, "^%[WeirdLoot%] Your loot session does not match", "with the session text")
    H.eq(chat[2].target, "Driftb", "whispered the client with no session")
    like(strip(asker.printed[#asker.printed]), "Whispering Drifta, Driftb, 3 seconds apart", "summary line")
    F.advanceClock(10)
    H.pump(asker, 0.1)
    H.eq(whispers(), 2, "nobody is whispered twice")
end)

H.test("end to end: ver3 posts plain names to raid chat", function()
    local lm, old, asker = H.makeWorld("Lootboss", true), H.makeWorld("Oldbuild", false), H.makeWorld("Asker", false)
    local worlds = { lm, old, asker }
    raid(worlds, {})
    setSession(lm, 412); setSession(old, 409); setSession(asker, 412)
    old.addon.version = "1.0.0"
    local _, chat, deliver = wireClients(worlds)

    asker.addon:RunVersionCheck(3)
    deliver()
    F.advanceClock(3)
    H.pump(asker, 0.1)
    H.eq(#chat, 1, "one raid line: the out-of-date player is not also on the /reload line")
    H.eq(chat[1].chatType, "RAID", "sent to raid chat")
    H.eq(chat[1].text, "[WeirdLoot] Out of date, please update: Oldbuild", "plain name")
end)

H.test("routing: the query never reaches the old notifier, and a switched-off client stays silent", function()
    local asker, off, other = H.makeWorld("Asker", false), H.makeWorld("Offchar", false), H.makeWorld("Other", false)
    local worlds = { asker, off, other }
    raid(worlds, {})
    local addonMsgs, _, deliver = wireClients(worlds)
    off.addon.db.options.disabled = true
    other.addon.version = "1.0.0"

    asker.addon:RunVersionCheck(1)
    H.eq(addonMsgs[1].prefix, "WLVC", "the query uses its own prefix")
    H.check(addonMsgs[1].prefix ~= "WLVER", "never the notifier's prefix")
    deliver()
    H.eq(#other.printed, 0, "an out-of-date peer is not nagged by the query (the old parser would read Q:<id> as a minimum)")
    F.advanceClock(3)
    H.pump(asker, 0.1)
    like(strip(asker.printed[#asker.printed]), "^No reply %(2/3%): Offchar$", "the switched-off client did not answer")
end)

H.test("a second check waits for the first, and nobody in a group means no query", function()
    local asker = H.makeWorld("Asker", false)
    local addonMsgs = wireClients({ asker })
    asker.env.GetNumRaidMembers = function() return 0 end
    asker.env.GetNumPartyMembers = function() return 0 end
    asker.addon:RunVersionCheck(1)
    H.eq(#addonMsgs, 0, "no query outside a group")
    like(asker.printed[1], "not in a group", "says why")

    asker.env.GetNumRaidMembers = function() return 2 end
    asker.addon:RunVersionCheck(1)
    asker.addon:RunVersionCheck(1)
    H.eq(#addonMsgs, 1, "one query while a check is pending")
    like(asker.printed[#asker.printed], "already running", "says why")
end)

F.endSuite()
