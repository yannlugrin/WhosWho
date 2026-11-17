-- luacheck: allow defined, ignore 121 122 131 143
-- Offline suite: clients exchanging announcements, GETs and RECs over a simulated add-on channel. Each logged-in
-- character runs the shipping files in its own environment; accounts keep their saved data between sessions.
-- Run from the add-on root: lua Tests/Comm-Test.lua [root]

local root = (arg and arg[1]) or "."
dofile(root .. "/Tests/Support/Bit.lua")

local FILES = {
    "Crypto/Slicing.lua", "Crypto/SHA512.lua", "Crypto/Ed25519.lua",
    "Core/Core.lua", "Core/Store.lua", "Core/Migrations.lua", "Core/Record.lua", "Core/Identity.lua", "Core/AutomaticChanges.lua",
    "Core/People.lua", "Core/LinkedAccounts.lua", "Core/Resolver.lua", "Core/RecordVerification.lua", "Core/GuildSettings.lua", "Core/GuildRecord.lua", "Core/GuildList.lua",
    "Comm/Diagnostic.lua", "Comm/Codec.lua", "Comm/Scopes.lua", "Comm/Protocol.lua",
}
local chunks = {}
for i, file in ipairs(FILES) do chunks[i] = assert(loadfile(root .. "/" .. file)) end

local failures, checks = 0, 0
local function check(ok, label)
    checks = checks + 1
    if not ok then
        failures = failures + 1
        print("FAIL " .. label)
    end
end

local function copy(t)
    if type(t) ~= "table" then return t end
    local out = {}
    for k, v in pairs(t) do out[k] = copy(v) end
    return out
end

-- World ------------------------------------------------------------------------------------------

local world = { clock = 1000, timers = {}, messages = {}, log = {}, characters = {}, group = {} }
-- The server time when the world's clock started: GetServerTime follows the world's clock from it.
local SERVER_TIME_START = os.time()

local function character(name, guid, classID, guild)
    local c = { name = name, guid = guid, classID = classID, raceID = 1, level = 10, guild = guild, friends = {} }
    world.characters[name] = c
    return c
end

local function online(name)
    local c = world.characters[name]
    return c and c.session and c.session.online and c.session or nil
end

local function guildMembers(guild)
    local members = {}
    for _, c in pairs(world.characters) do
        if guild and c.guild == guild then members[#members + 1] = c end
    end
    table.sort(members, function(a, b) return a.name < b.name end)
    return members
end

local function inGroup(c)
    for _, member in ipairs(world.group) do
        if member == c then return true end
    end
    return false
end

-- Records serialized by one client and read by another: the libraries themselves are not under test.
local serialized = {}
local LibSerialize = {
    Serialize = function(_, value)
        serialized[#serialized + 1] = copy(value)
        return "S" .. #serialized
    end,
    Deserialize = function(_, text)
        local value = serialized[tonumber(text:match("^S(%d+)$") or 0)]
        return value ~= nil, copy(value)
    end,
}
local function same(_, text) return text end
-- Payloads unpacked by any client: one refused before unpacking doesn't count.
local unpackedCount = 0
local LibDeflate = {
    CompressDeflate = same,
    DecompressDeflate = function(_, text)
        unpackedCount = unpackedCount + 1
        return text
    end,
    EncodeForWoWAddonChannel = same, DecodeForWoWAddonChannel = same, EncodeForPrint = same, DecodeForPrint = same,
}

local function send(session, text, distribution, target, onSent)
    local messageType = text:match("^%d+ (%u+)")
    world.log[#world.log + 1] = {
        from = session.character.name, type = messageType, distribution = distribution, target = target, text = text,
    }
    world.messages[#world.messages + 1] = {
        from = session, text = text, distribution = distribution, target = target, onSent = onSent,
    }
end

local function deliver(message)
    local sender = message.from.character
    if message.onSent then message.onSent() end

    local receivers = {}
    -- WoW Forever: a character that joined its guild this session reaches no one on GUILD (see Scopes.CanSendOnGuild).
    if message.distribution == "GUILD" and message.from.joinedGuild then
        return
    elseif message.distribution == "GUILD" then
        for _, c in ipairs(guildMembers(sender.guild)) do receivers[#receivers + 1] = online(c.name) end
    elseif message.distribution == "PARTY" or message.distribution == "RAID" then
        for _, c in ipairs(world.group) do receivers[#receivers + 1] = online(c.name) end
    elseif message.distribution == "WHISPER" then
        -- Offline: lost without a word.
        receivers[1] = online(message.target)
    elseif message.distribution == "BNET" then
        -- To a game account: the character its account plays now, which gets BN_CHAT_MSG_ADDON with the sender's.
        for _, c in pairs(world.characters) do
            local session = c.session
            if session and session.online and session.account.gameAccountID == message.target then
                for _, frame in ipairs(session.frames) do
                    if frame.events.BN_CHAT_MSG_ADDON and frame.scripts.OnEvent then
                        frame.scripts.OnEvent(frame, "BN_CHAT_MSG_ADDON", "WhosWho", message.text, "WHISPER",
                            message.from.account.gameAccountID)
                    end
                end
            end
        end
        return
    end
    for _, session in ipairs(receivers) do
        if session.comm then session.comm("WhosWho", message.text, message.distribution, sender.name) end
    end
end

local function busyFrames()
    local frames = {}
    for _, c in pairs(world.characters) do
        local session = c.session
        if session and session.online then
            for _, frame in ipairs(session.frames) do
                if frame.shown and frame.scripts.OnUpdate then frames[#frames + 1] = frame end
            end
        end
    end
    return frames
end

-- Delivers messages and runs OnUpdate scripts (signature verification) until nothing moves.
local function settle()
    for _ = 1, 10000 do
        local message = table.remove(world.messages, 1)
        if message then
            deliver(message)
        else
            local frames = busyFrames()
            if not frames[1] then return end
            for _, frame in ipairs(frames) do frame.scripts.OnUpdate(frame, 0.016) end
        end
    end
    error("the world never settled")
end

local function run(seconds)
    local target = world.clock + seconds
    settle()
    while true do
        table.sort(world.timers, function(a, b) return a.at < b.at end)
        local timer = world.timers[1]
        if not timer or timer.at > target then break end
        table.remove(world.timers, 1)
        world.clock = timer.at
        if timer.session.online then timer.fn() end
        settle()
    end
    world.clock = target
end

-- Sessions ---------------------------------------------------------------------------------------

local function fire(session, event, ...)
    for _, frame in ipairs(session.frames) do
        if frame.events[event] and frame.scripts.OnEvent then frame.scripts.OnEvent(frame, event, ...) end
    end
end

-- The frame handling the messages a session received (Protocol's queue): the last of the frames waiting for the end of
-- combat, Protocol loading after RecordVerification.
local function inboxFrame(session)
    local found
    for _, frame in ipairs(session.frames) do
        if frame.events.PLAYER_REGEN_ENABLED and frame.scripts.OnUpdate then found = frame end
    end
    return found
end

-- Saved values missing, from the defaults.
local function fillDefaults(saved, defaults)
    for k, v in pairs(defaults) do
        if saved[k] == nil then
            saved[k] = copy(v)
        elseif type(v) == "table" and type(saved[k]) == "table" then
            fillDefaults(saved[k], v)
        end
    end
end

-- Saved values equal to their defaults removed, empty tables included, as AceDB does on PLAYER_LOGOUT.
local function removeDefaults(saved, defaults)
    for k, v in pairs(defaults) do
        if type(v) == "table" and type(saved[k]) == "table" then
            removeDefaults(saved[k], v)
            if next(saved[k]) == nil then saved[k] = nil end
        elseif saved[k] == v then
            saved[k] = nil
        end
    end
end

local function newEnvironment(session)
    local account, c = session.account, session.character
    local env = setmetatable({}, { __index = _G })

    local function unitCharacter(unit)
        if unit == "player" then return c end
        local i = tonumber(unit:match("^party(%d+)$") or 0)
        local others = {}
        for _, member in ipairs(world.group) do
            if member ~= c then others[#others + 1] = member end
        end
        return others[i]
    end

    env.print = function() end
    env.time = function() return world.clock end
    env.GetTime = function() return world.clock end
    env.GetServerTime = function() return SERVER_TIME_START + world.clock end
    env.debugprofilestop = os.clock
    env.fastrandom = math.random
    env.GetCursorPosition = function() return 0.5, 0.25 end
    env.strlenutf8 = function(s) return select(2, s:gsub("[^\128-\191]", "")) end
    env.geterrorhandler = function() return error end
    env.Enum = { GameRule = {} }
    env.SlashCmdList = {}
    env.C_AddOns = { GetAddOnMetadata = function() return c.addonVersion end }
    env.C_CreatureInfo = { GetClassInfo = function(classID) if classID <= 13 then return {} end end }

    env.UnitGUID = function(unit)
        local u = unitCharacter(unit)
        return u and u.guid
    end
    env.UnitFullName = function(unit)
        local u = unitCharacter(unit)
        if not u then return nil end
        return u.name:match("^(%S+) (.+)$")
    end
    env.UnitClass = function() return nil, nil, c.classID end
    env.UnitRace = function() return nil, nil, c.raceID end
    env.GetMaxLevelForPlayerExpansion = function() return 60 end
    env.UnitLevel = function(unit)
        local u = unitCharacter(unit)
        return u and u.level
    end
    env.UnitIsConnected = function(unit)
        local u = unitCharacter(unit)
        return u ~= nil and online(u.name) ~= nil
    end
    env.IsResting = function() return c.resting == true end
    env.UnitAffectingCombat = function() return c.inCombat == true end
    env.Logout, env.Quit = function() end, function() end
    env.StaticPopupDialogs = { CAMP = { OnCancel = function() end }, QUIT = { OnHide = function() end } }
    env.hooksecurefunc = function(target, name, hook)
        if type(target) == "string" then target, name, hook = env, target, name end
        local original = target[name]
        target[name] = function(...)
            original(...)
            hook(...)
        end
    end

    -- My roster: empty from the login until the roster I request comes back, session.rosterDelay seconds later; then
    -- the guild's members, but those in session.rosterUnlisted until the next roster I request comes back.
    local function roster()
        local members = {}
        if not session.rosterLoaded then return members end
        for _, member in ipairs(guildMembers(c.guild)) do
            if not (session.rosterUnlisted and session.rosterUnlisted[member.name]) then members[#members + 1] = member end
        end
        return members
    end

    env.IsInGuild = function() return c.guild ~= nil end
    -- Battle.net: the accounts in this account's bnetFriends, each with the character it plays now, if any.
    env.BNET_CLIENT_WOW, env.WOW_PROJECT_ID = "WoW", 18
    env.BNConnected = function() return true end
    env.BNGetNumFriends = function() return #(account.bnetFriends or {}) end
    env.C_BattleNet = {
        GetFriendAccountInfo = function(i)
            local friend = (account.bnetFriends or {})[i]
            if not friend then return nil end
            local playing
            for _, other in pairs(world.characters) do
                if other.session and other.session.online and other.session.account == friend then playing = other end
            end
            return {
                battleTag = friend.name .. "#1234",
                gameAccountInfo = playing and {
                    isOnline = true, clientProgram = "WoW", wowProjectID = 18, characterName = playing.name,
                    playerGuid = playing.guid, gameAccountID = friend.gameAccountID,
                } or { isOnline = false },
            }
        end,
        SendGameData = function(gameAccountID, _, text)
            send(session, text, "BNET", gameAccountID)
            return 0
        end,
    }
    env.CanGuildInvite = function() return c.guild ~= nil and (c.rankIndex or 5) <= 1 end
    env.GetGuildInfo = function() return c.guild and "Guild " .. c.guild or nil end
    env.C_EventUtils = { IsEventValid = function() return true end }
    -- Right after joining, the game may give the roster before the guild's club ID (session.clubIdHidden).
    env.C_Club = { GetGuildClubId = function() return not session.clubIdHidden and c.guild or nil end }
    env.GetNumGuildMembers = function() return #roster() end
    env.GetGuildRosterInfo = function(i)
        local member = roster()[i]
        local info = { member.name }
        info[3], info[4], info[9], info[17] = member.rankIndex or 5, member.level, online(member.name) ~= nil, member.guid
        return unpack(info, 1, 17)
    end
    env.C_GuildInfo = {
        GuildRoster = function()
            world.timers[#world.timers + 1] = { at = world.clock + (session.rosterDelay or 0), session = session, fn = function()
                session.rosterLoaded, session.rosterUnlisted = true, nil
                fire(session, "GUILD_ROSTER_UPDATE")
            end }
        end,
        MemberExistsByName = function(name)
            for _, member in ipairs(roster()) do
                if member.name == name then return true end
            end
            return false
        end,
        -- Edit Officer Note (12) and Modify Guild Info (13) for the guild master and rank index 1.
        GuildControlGetRankFlags = function(rankOrder) return { [12] = rankOrder <= 2, [13] = rankOrder <= 2 } end,
    }

    local function friendInfo(friend)
        return { name = friend.name, guid = friend.guid, connected = online(friend.name) ~= nil }
    end
    env.C_FriendList = {
        GetNumFriends = function() return #c.friends end,
        GetFriendInfoByIndex = function(i) return c.friends[i] and friendInfo(c.friends[i]) end,
        GetFriendInfo = function(name)
            for _, friend in ipairs(c.friends) do
                if friend.name == name then return friendInfo(friend) end
            end
            return nil
        end,
    }

    env.IsInGroup = function() return inGroup(c) end
    env.IsInRaid = function() return false end
    env.GetNumSubgroupMembers = function() return inGroup(c) and #world.group - 1 or 0 end
    env.GetNumGroupMembers = function() return inGroup(c) and #world.group or 0 end

    env.C_Timer = {
        After = function(seconds, fn)
            world.timers[#world.timers + 1] = { at = world.clock + seconds, session = session, fn = fn }
        end,
    }
    env.C_ChatInfo = {
        SendAddonMessage = function(_, text, distribution, target) send(session, text, distribution, target) end,
    }
    env.ChatFrame_AddMessageEventFilter = function() end
    env.CreateFrame = function()
        local frame = { events = {}, scripts = {}, shown = true }
        function frame:RegisterEvent(event) self.events[event] = true end
        function frame:SetScript(name, fn) self.scripts[name] = fn end
        function frame:Show() self.shown = true end
        function frame:Hide() self.shown = false end
        session.frames[#session.frames + 1] = frame
        return frame
    end

    local AceComm = {
        Embed = function(_, target)
            function target:RegisterComm(_, method) session.comm = method end
            function target:SendCommMessage(_, text, distribution, name, _, callbackFn, callbackArg)
                send(session, text, distribution, name, callbackFn and function() callbackFn(callbackArg, #text, #text) end)
            end
        end,
    }
    -- Like AceDB: the defaults fill what the saved data lacks, and PLAYER_LOGOUT removes them again before the
    -- add-on's own handler runs (see logout).
    local AceDB = {
        New = function(_, _, defaults)
            account.saved = account.saved or { global = {}, profile = {} }
            fillDefaults(account.saved.global, defaults.global)
            fillDefaults(account.saved.profile, defaults.profile)
            session.defaults = defaults
            return account.saved
        end,
    }
    local AceLocale = {
        GetLocale = function() return setmetatable({}, { __index = function(_, key) return key end }) end,
    }
    local libraries = {
        ["AceComm-3.0"] = AceComm, ["AceDB-3.0"] = AceDB, ["AceLocale-3.0"] = AceLocale,
        LibSerialize = LibSerialize, LibDeflate = LibDeflate,
    }
    env.LibStub = function(name) return assert(libraries[name], name) end

    return env
end

local nextGameAccountID = 0
local function account(name)
    nextGameAccountID = nextGameAccountID + 1
    return { name = name, gameAccountID = nextGameAccountID }
end

-- how: nil for a login long after the account's last logout, which is then forgotten (the world's clock does not move
-- while every character of the account is offline), "relog" for a login right after it, "reload" for a /reload, as
-- PLAYER_ENTERING_WORLD tells.
local function login(acc, c, how)
    assert(not online(c.name), c.name .. " is already online")
    local identity = acc.saved and acc.saved.global.identity
    if not how and identity then identity.lastLogout = nil end
    -- The UI files are not loaded: no first-login prompt.
    local session = { account = acc, character = c, frames = {}, online = true, ns = { IdentityDialogs = { AskToLink = function() end }, Launcher = { Register = function() end }, Tooltip = { Register = function() end } } }
    c.session = session
    session.env = newEnvironment(session)
    for _, chunk in ipairs(chunks) do
        setfenv(chunk, session.env)
        chunk("WhosWho", session.ns)
    end
    fire(session, "ADDON_LOADED", "WhosWho")
    fire(session, "PLAYER_LOGIN")
    fire(session, "PLAYER_ENTERING_WORLD", how ~= "reload", how == "reload")
    -- The friend list arrives after login.
    fire(session, "FRIENDLIST_UPDATE")
    return session
end

-- PLAYER_LOGOUT, after AceDB removed the defaults: a logout's last event, or a /reload's.
local function endSession(session)
    local saved, defaults = session.account.saved, session.defaults
    removeDefaults(saved.global, defaults.global)
    removeDefaults(saved.profile, defaults.profile)
    fire(session, "PLAYER_LOGOUT")
    session.online = false
end

-- A logout: the countdown starts, then runs out.
local function logout(session)
    fire(session, "PLAYER_CAMPING")
    endSession(session)
end

-- A /reload: PLAYER_LOGOUT, then the same character loads again.
local function reload(session)
    endSession(session)
    return login(session.account, session.character, "reload")
end

-- Ends a session without PLAYER_LOGOUT, like a crash or a lost connection.
local function disconnect(session)
    session.online = false
end

local function slash(session, input)
    session.env.SlashCmdList.WHOSWHO(input)
end

local function levelUp(session)
    session.character.level = session.character.level + 1
    fire(session, "PLAYER_LEVEL_UP", session.character.level)
end

-- A chat whisper: CHAT_MSG_WHISPER_INFORM on the sender's client, CHAT_MSG_WHISPER on the receiver's (the text, then
-- name and GUID of the other player in arguments 2 and 12).
local function whisper(session, c, text)
    text = text or "hi"
    fire(session, "CHAT_MSG_WHISPER_INFORM", text, c.name, nil, nil, nil, nil, nil, nil, nil, nil, nil, c.guid)
    local receiver = online(c.name)
    if receiver then
        local from = session.character
        fire(receiver, "CHAT_MSG_WHISPER", text, from.name, nil, nil, nil, nil, nil, nil, nil, nil, nil, from.guid)
    end
end

local function sent(filter)
    local n = 0
    for _, entry in ipairs(world.log) do
        local match = true
        for k, v in pairs(filter) do
            if entry[k] ~= v then match = false end
        end
        if match then n = n + 1 end
    end
    return n
end

-- Who's Who is here, from a copy without a version, as every test client is.
local HELLO = "2 HELLO -"

local function clearLog()
    world.log = {}
end

-- The ID of the person holding the character on that client, nil when none does.
local function holderId(session, guid)
    local person = session.ns.People.Find(guid)
    return person and person.id
end

local function state(session, guid)
    local _, entry = session.ns.People.Find(guid)
    return entry and entry.state
end

-- Characters -------------------------------------------------------------------------------------

local GUILD = 22835221
local WARRIOR, MAGE, PRIEST, ROGUE = 1, 8, 5, 4

local annAccount, bobAccount, catAccount, danAccount, eveAccount =
    account("Ann"), account("Bob"), account("Cat"), account("Dan"), account("Eve")
local annMain = character("Ann Main", "Player-1-0000A001", MAGE, GUILD)
local annAlt = character("Ann Alt", "Player-1-0000A002", PRIEST, GUILD)
local bobMain = character("Bob Main", "Player-1-0000B001", WARRIOR, GUILD)
local catMain = character("Cat Main", "Player-1-0000C001", ROGUE, GUILD)
local danMain = character("Dan Main", "Player-1-0000D001", MAGE)
local eveMain = character("Eve Main", "Player-1-0000E001", MAGE)
annMain.friends = { danMain, bobMain }

-- A first link -----------------------------------------------------------------------------------

local dan = login(danAccount, danMain)
local ann = login(annAccount, annMain)
run(1)
check(sent({ from = "Ann Main" }) == 1 and sent({ from = "Ann Main", text = HELLO, distribution = "GUILD" }) == 1,
    "before a character is linked, only a HELLO to the guild")
clearLog()
slash(ann, "link")
run(1)
check(sent({ from = "Ann Main" }) == 0, "a change waits")
run(30)
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1, "a new revision is announced to the guild")
check(sent({ from = "Ann Main", type = "ANNOUNCE", target = "Dan Main" }) == 1, "and to an online friend outside the guild")
check(sent({ from = "Ann Main", type = "ANNOUNCE", target = "Bob Main" }) == 0, "a friend in the guild gets no copy of their own")
check(sent({ from = "Ann Main", type = "REC" }) == 0, "no REC goes out without a GET")
local annId = ann.ns.Identity.Id()
check(ann.ns.People.Get(annId) == nil, "my own REC coming back from the guild is ignored")

-- Login announcement, GET, REC, confirmation -----------------------------------------------------------

-- Without a linked character, Bob would take nothing that arrives. He links while Ann is offline.
logout(ann)
local bob = login(bobAccount, bobMain)
slash(bob, "link")
run(30)
clearLog()
ann = login(annAccount, annMain)
run(1)
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1, "login announcement on the guild")
check(sent({ from = "Bob Main", type = "GET", target = "Ann Main" }) == 1, "a guild member without the record asks for it")
check(state(bob, annMain.guid) == nil, "the confirmation waits for the record")
run(5)
check(sent({ from = "Ann Main", type = "REC", target = "Bob Main", distribution = "WHISPER" }) == 1,
    "a requester alone on the guild channel gets the REC by whisper")
check(sent({ from = "Ann Main", type = "REC", distribution = "GUILD" }) == 0, "no guild REC for one requester")
check(state(bob, annMain.guid) == "confirmed", "record verified and accepted, then the waiting confirmation applied")
check(bob.ns.People.Nickname(annId) == "Ann Main", "Bob knows Ann by her main's name")

fire(bob, "GUILD_ROSTER_UPDATE")
check(select(2, bob.ns.People.Find(annMain.guid)).guild == GUILD, "the roster gives a confirmed character its guild")

-- Level-up --------------------------------------------------------------------------------------------

clearLog()
levelUp(ann)
run(1)
check(select(2, bob.ns.People.Find(annMain.guid)).level == 11, "a level-up announcement updates the level")
check(sent({ type = "GET" }) == 0, "same revision: no GET")
check(bob.ns.People.Get(annId).signedRecord.chars[annMain.guid].raceID == 1, "the record gives each character's race")

annMain.level = 59
levelUp(ann)
run(30)
local reachedAt = bob.ns.People.Get(annId).signedRecord.chars[annMain.guid].maxLevelAt
check(reachedAt ~= nil and sent({ from = "Bob Main", type = "GET", target = "Ann Main" }) == 1,
    "reaching the highest level makes a new revision, which gives when")
annMain.level = 11

-- A GET answered by a REC that just left is not answered again ---------------------------------------

clearLog()
bob.ns.Protocol:SendCommMessage("WhosWho", "2 GET " .. annId, "WHISPER", "Ann Main")
run(10)
check(sent({ from = "Ann Main", type = "REC" }) == 0, "a GET within 30 seconds of the REC reaching that player is ignored")
run(30)
bob.ns.Protocol:SendCommMessage("WhosWho", "2 GET " .. annId, "WHISPER", "Ann Main")
run(10)
check(sent({ from = "Ann Main", type = "REC", target = "Bob Main" }) == 1, "later, a GET is answered again")

-- Two requesters on the guild share one REC ----------------------------------------------------------

local cat = login(catAccount, catMain)
slash(cat, "link")
run(30)
slash(ann, "nick Annie")
-- The revision change reaches both; the next ones come from GETs.
run(30)
check(bob.ns.People.Nickname(annId) == "Annie" and cat.ns.People.Nickname(annId) == "Annie",
    "a change of revision reaches every guild member online")

clearLog()
logout(bob)
logout(cat)
run(1)
bob = login(bobAccount, bobMain)
cat = login(catAccount, catMain)
run(1)
ann.ns.Protocol.LockSending()
slash(ann, "nick Ann")
run(10)
check(sent({ from = "Ann Main", type = "REC" }) == 0, "nothing goes out while sending is locked")
levelUp(ann)
run(1)
check(sent({ type = "GET", target = "Ann Main" }) == 2, "both guild members ask for the new revision")
ann.ns.Protocol.UnlockSending()
run(20)
check(sent({ from = "Ann Main", type = "REC", distribution = "GUILD" }) == 1, "the change goes to the guild once unlocked")
check(sent({ from = "Ann Main", type = "REC", distribution = "WHISPER", target = "Bob Main" }) == 0,
    "requesters reached by that REC leave the queue")
check(bob.ns.People.Nickname(annId) == "Ann" and cat.ns.People.Nickname(annId) == "Ann", "both have the new revision")

clearLog()
bob.ns.Protocol:SendCommMessage("WhosWho", "2 GET " .. annId, "WHISPER", "Ann Main")
cat.ns.Protocol:SendCommMessage("WhosWho", "2 GET " .. annId, "WHISPER", "Ann Main")
run(40)
check(sent({ from = "Ann Main", type = "REC" }) == 0, "GETs that crossed a guild REC are ignored")
bob.ns.Protocol:SendCommMessage("WhosWho", "2 GET " .. annId, "WHISPER", "Ann Main")
cat.ns.Protocol:SendCommMessage("WhosWho", "2 GET " .. annId, "WHISPER", "Ann Main")
run(10)
check(sent({ from = "Ann Main", type = "REC", distribution = "GUILD" }) == 1
    and sent({ from = "Ann Main", type = "REC", distribution = "WHISPER" }) == 0,
    "two requesters on the guild get one REC there")

-- One wait for every REC ----------------------------------------------------------------------------

local function getFromBob()
    bob.ns.Protocol:SendCommMessage("WhosWho", "2 GET " .. annId, "WHISPER", "Ann Main")
end

run(40)
clearLog()
slash(ann, "nick Ann Waits")
run(5)
getFromBob()
run(5)
check(sent({ from = "Ann Main", type = "REC" }) == 0, "a GET does not bring forward the wait of a change")
run(6)
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1
    and sent({ from = "Ann Main", type = "REC", target = "Bob Main" }) == 1,
    "the change is announced 15 seconds after it, and the waiting GET is answered then")

run(40)
clearLog()
slash(ann, "nick Ann Waits More")
run(13)
getFromBob()
run(3)
check(sent({ from = "Ann Main", type = "ANNOUNCE" }) == 0 and sent({ from = "Ann Main", type = "REC" }) == 0,
    "a GET with less than 5 seconds left pushes the send back")
run(3)
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1
    and sent({ from = "Ann Main", type = "REC", target = "Bob Main" }) == 1, "then everything goes out")

run(40)
clearLog()
getFromBob()
for _ = 1, 75 do
    run(4)
    getFromBob()
end
run(1)
check(sent({ from = "Ann Main", type = "REC", target = "Bob Main" }) == 1,
    "GETs that keep coming delay the answer by 300 seconds at most")

-- An alt ---------------------------------------------------------------------------------------------

logout(ann)
ann = login(annAccount, annAlt)
run(1)
check(sent({ from = "Ann Alt", type = "ANNOUNCE" }) == 0 and sent({ from = "Ann Alt", text = HELLO }) > 0,
    "an unlinked character does not announce my identity, only says hello")
clearLog()
slash(ann, "link")
run(30)
check(holderId(bob, annAlt.guid) == annId and state(bob, annAlt.guid) == "confirmed"
    and select(2, bob.ns.People.Find(annAlt.guid)).level == annAlt.level,
    "an alt linked while played arrives confirmed, with its level: its announcement waits for the record")
check(sent({ type = "GET", target = "Ann Alt" }) == 2 and sent({ from = "Ann Alt", type = "REC", distribution = "GUILD" }) == 1
    and sent({ from = "Ann Alt", type = "REC" }) == 1,
    "the guild members ask for the new revision, and get one REC on the guild")
logout(ann)
run(1)

-- Asking again --------------------------------------------------------------------------------------

ann = login(annAccount, annMain)
run(1)
slash(ann, "nick Ann Again")
clearLog()
disconnect(ann)
ann = login(annAccount, annMain)
run(1)
check(sent({ from = "Bob Main", type = "GET" }) == 1, "an announcement with a newer revision is answered by a GET")
disconnect(ann)
run(61)
check(sent({ from = "Bob Main", type = "GET" }) == 2, "without a REC, the GET is sent once more after 60 seconds")
run(120)
check(sent({ from = "Bob Main", type = "GET" }) == 2, "and no more")

clearLog()
ann = login(annAccount, annMain)
run(1)
check(sent({ from = "Bob Main", type = "GET" }) == 1, "the next announcement asks again")
logout(ann)
run(120)
check(sent({ from = "Bob Main", type = "GET" }) == 1, "a logout announcement cancels the GET waiting for an answer")
check(state(bob, annMain.guid) == "confirmed" and select(2, bob.ns.People.Find(annMain.guid)).level == annMain.level,
    "the logout announcement is still a confirmation")

-- Strangers and forgeries ---------------------------------------------------------------------------

local eve = login(eveAccount, eveMain)
slash(eve, "link")
run(10)
local eveId = eve.ns.Identity.Id()
local unpackedBefore = unpackedCount
eve.ns.Protocol:SendCommMessage("WhosWho", eve.ns.Codec.RecordUpdate(eve.ns.Identity.SignedRecord(true)), "WHISPER", "Bob Main")
run(1)
check(bob.ns.People.Get(eveId) == nil, "a REC whispered by a stranger is ignored")
check(unpackedCount == unpackedBefore, "without being unpacked")

ann = login(annAccount, annMain)
run(10)
local forged = ann.ns.Identity.SignedRecord(true)
forged.rev, forged.nickname = forged.rev + 1, "Forged"
cat.ns.Protocol:SendCommMessage("WhosWho", cat.ns.Codec.RecordUpdate(forged), "GUILD")
run(1)
check(bob.ns.People.Nickname(annId) == "Ann Again", "a REC with a broken signature is refused")

-- Requesters in my guild and my group ----------------------------------------------------------------------

world.group = { annMain, bobMain, danMain }
ann.ns.settings.scopes.group = true
run(40)
clearLog()
bob.ns.Protocol:SendCommMessage("WhosWho", "2 GET " .. annId, "WHISPER", "Ann Main")
dan.ns.Protocol:SendCommMessage("WhosWho", "2 GET " .. annId, "WHISPER", "Ann Main")
run(10)
check(sent({ from = "Ann Main", type = "REC", distribution = "PARTY" }) == 1
    and sent({ from = "Ann Main", type = "REC", distribution = "GUILD" }) == 0
    and sent({ from = "Ann Main", type = "REC", distribution = "WHISPER" }) == 0,
    "alone in my guild but with another requester in my group: one REC on PARTY for both")

-- A and B in my guild, B and C in my group (the README's first example).
world.group = { annMain, bobMain, danMain }
run(40)
clearLog()
cat.ns.Protocol:SendCommMessage("WhosWho", "2 GET " .. annId, "WHISPER", "Ann Main")
bob.ns.Protocol:SendCommMessage("WhosWho", "2 GET " .. annId, "WHISPER", "Ann Main")
dan.ns.Protocol:SendCommMessage("WhosWho", "2 GET " .. annId, "WHISPER", "Ann Main")
run(10)
check(sent({ from = "Ann Main", type = "REC", distribution = "GUILD" }) == 1
    and sent({ from = "Ann Main", type = "REC", distribution = "PARTY" }) == 0
    and sent({ from = "Ann Main", type = "REC", target = "Dan Main" }) == 1
    and sent({ from = "Ann Main", type = "REC" }) == 2,
    "two in my guild, one more in my group: one REC on GUILD and one whisper")

-- A and B in my guild, A, B and C in my group.
world.group = { annMain, bobMain, catMain, danMain }
run(40)
clearLog()
cat.ns.Protocol:SendCommMessage("WhosWho", "2 GET " .. annId, "WHISPER", "Ann Main")
bob.ns.Protocol:SendCommMessage("WhosWho", "2 GET " .. annId, "WHISPER", "Ann Main")
dan.ns.Protocol:SendCommMessage("WhosWho", "2 GET " .. annId, "WHISPER", "Ann Main")
run(10)
check(sent({ from = "Ann Main", type = "REC", distribution = "PARTY" }) == 1
    and sent({ from = "Ann Main", type = "REC" }) == 1,
    "everyone in my group, two also in my guild: one REC on PARTY only")
world.group = {}
ann.ns.settings.scopes.group = false

-- Sharing with an alt of a player my scopes allow --------------------------------------------------------

do
    local Scopes, settings = bob.ns.Scopes, bob.ns.settings
    check(Scopes.Allows("Ann Alt"), "Ann Alt is in my guild")
    annAlt.guild = nil
    check(Scopes.Allows("Ann Alt"), "out of my guild, Ann Alt is still allowed: Ann Main is confirmed in it")
    settings.scopes.guild = false
    check(not Scopes.Allows("Ann Alt"), "not once the Guild scope is off")
    settings.scopes.guild = true
    local annMainEntry, annAltEntry = select(2, bob.ns.People.Find(annMain.guid)), select(2, bob.ns.People.Find(annAlt.guid))
    annAltEntry.guild, annMainEntry.state = nil, "listed"
    check(not Scopes.Allows("Ann Alt"), "the guild of a character only listed does not count")
    annMainEntry.state = "confirmed"
    annAlt.guild = GUILD
    check(not Scopes.Allows("Eve Main"), "a stranger is not allowed")
end

-- Whispers ----------------------------------------------------------------------------------------------

do
    local function eveSends(text) eve.ns.Protocol:SendCommMessage("WhosWho", text, "WHISPER", "Bob Main") end
    local function eveAnnouncement() return eve.ns.Codec.Announcement(eveId, eve.ns.Identity.Revision(), eveMain.level, true, false, nil, nil, 0) end
    local function eveRecord() return eve.ns.Codec.RecordUpdate(eve.ns.Identity.SignedRecord(true)) end

    bob.ns.settings.scopes.whispers = true
    clearLog()
    whisper(eve, bobMain)
    eveSends(eveAnnouncement())
    eveSends(eveRecord())
    run(1)
    check(sent({ from = "Bob Main", type = "GET" }) == 0 and bob.ns.People.Get(eveId) == nil,
        "a player who only whispered me is not asked for their record, and their REC is ignored")
    check(not bob.ns.Scopes.BroadcastAudience().names[1], "nor is in my audience")

    local whisperedAt = world.clock
    whisper(bob, eveMain)
    -- Their answer keeps my whisper.
    whisper(eve, bobMain)
    eveSends(eveAnnouncement())
    eveSends(eveRecord())
    run(1)
    check(sent({ from = "Bob Main", type = "GET" }) == 1 and state(bob, eveMain.guid) == "confirmed",
        "once I whisper them, they are asked and their REC is stored")
    check(select(2, bob.ns.People.Find(eveMain.guid)).whisperedAt == whisperedAt,
        "the stored character keeps when I whispered it")
    check(bob.ns.Scopes.BroadcastAudience().names[1] == "Eve Main" and not bob.ns.Scopes.LoginAudience().names[1],
        "and, whispered this session, in my broadcasts' audience, not in my login's")

    logout(bob)
    bob = login(bobAccount, bobMain)
    run(1)
    check(bob.ns.Scopes.Allows("Eve Main"), "after a reload, the saved whisper still allows the player")
    check(bob.ns.Scopes.SenderGuid("Eve Main") == eveMain.guid, "and gives the sender's GUID")
    bob.ns.settings.scopes.whispers = false
    check(not bob.ns.Scopes.Allows("Eve Main"), "not once the Whispers scope is off")
    bob.ns.settings.scopes.whispers = true

    run(3 * 3600)
    check(not bob.ns.Scopes.Allows("Eve Main"), "past the whisper window, the player is no longer allowed")
    check(bob.ns.Scopes.SenderGuid("Eve Main") == nil, "nor gives the sender's GUID")
    logout(bob)
    check(next(bobAccount.saved.global.whispers) == nil
        and select(2, bob.ns.People.Find(eveMain.guid)).whisperedAt == nil,
        "logout removes the whispers and clears the whisperedAt older than the window")
    bob = login(bobAccount, bobMain)
    run(1)
    bob.ns.settings.whisperHours = 168
    whisper(bob, eveMain)
    run(3 * 3600)
    check(bob.ns.Scopes.Allows("Eve Main"), "a longer window keeps the player allowed")
    bob.ns.Scopes.ForgetWhispers()
    check(not bob.ns.Scopes.Allows("Eve Main") and select(2, bob.ns.People.Find(eveMain.guid)).whisperedAt == nil
        and next(bobAccount.saved.global.whispers) == nil, "clearing the whisper history stops sharing with them")
    bob.ns.settings.whisperHours = 3
    bob.ns.settings.scopes.whispers = false
end

-- Removing a character while a holder is offline -------------------------------------------------------

logout(bob)
logout(ann)
ann = login(annAccount, annAlt)
clearLog()
slash(ann, "unlink")
run(30)
check(sent({ from = "Ann Alt", type = "NOID", distribution = "GUILD" }) == 1
    and sent({ from = "Ann Alt", type = "ANNOUNCE" }) == 0,
    "a character unlinked while played declares no identity, without the identity ID")
bob = login(bobAccount, bobMain)
local changesBefore = #bob.ns.AutomaticChanges.List()
check(holderId(bob, annAlt.guid) == annId, "a player offline at the removal still lists the character at login")
run(10)
check(sent({ from = "Ann Alt", type = "NOID", target = "Bob Main" }) == 1
    and not bob.ns.People.Exists(annAlt.guid) and bob.ns.People.Get(annId) ~= nil,
    "the removed character's answer to their login, from the roster, removes it, and the identity stays")
check(#bob.ns.AutomaticChanges.List() == changesBefore, "silently")
logout(ann)
clearLog()
ann = login(annAccount, annAlt)
run(10)
check(sent({ from = "Ann Alt", type = "NOID" }) == 1
    and sent({ from = "Ann Alt", type = "ANNOUNCE" }) == 0
    and sent({ from = "Ann Alt", type = "GET" }) == 0 and sent({ from = "Bob Main", type = "GET" }) == 0,
    "at each login, the removed character declares no identity, and asks nothing")
clearLog()
levelUp(bob)
run(10)
check(sent({ from = "Ann Alt" }) == 0, "an anonymous character answers no announcement and asks for no record")

-- Unlinking every character -----------------------------------------------------------------------------

logout(bob)
logout(ann)
ann = login(annAccount, annMain)
slash(ann, "unlink")
run(30)
logout(ann)
run(1)
bob = login(bobAccount, bobMain)
run(1)
check(bob.ns.People.Get(annId) ~= nil, "a player offline at the last removal still holds the identity")
login(annAccount, annMain)
run(10)
check(bob.ns.People.Get(annId) == nil and not bob.ns.People.Exists(annMain.guid),
    "the last removed character declaring no identity makes others forget the identity")

-- Debug messages -----------------------------------------------------------------------------------------

local printed = {}
cat.env.print = function(...) printed[#printed + 1] = table.concat({ ... }, " ") end
levelUp(bob)
run(1)
check(not printed[1], "nothing printed while debug messages are off")
check(not cat.ns.Diagnostic.Messages()[1], "nothing logged while the diagnostic mode is off")
slash(cat, "debug on")
printed = {}
levelUp(bob)
run(1)
local traced = false
for _, line in ipairs(printed) do
    if line:find("Received, GUILD Bob Main: 2 ANNOUNCE " .. bob.ns.Identity.Id(), 1, true) then traced = true end
end
check(traced, "with debug messages on, a received announcement is printed")
local logged = cat.ns.Diagnostic.Messages()[1]
check(logged and not logged.sent and logged.distribution == "GUILD" and logged.name == "Bob Main"
    and logged.text:find("^2 ANNOUNCE " .. bob.ns.Identity.Id()), "and logged, most recent first")
cat = reload(cat)
check(cat.ns.Diagnostic.Messages()[1] ~= nil, "the log is kept across a /reload while the diagnostic mode is on")
slash(cat, "debug off")
cat = reload(cat)
check(not cat.ns.Diagnostic.Messages()[1], "and emptied at the logout after it is turned off")

clearLog()
slash(dan, "nick Danny")
run(10)
check(sent({ from = "Dan Main" }) == 0, "a change while nothing was ever linked sends nothing")

-- Reaching players who come later ------------------------------------------------------------------------

ann = annMain.session
slash(ann, "link")
slash(bob, "link")
run(30)

clearLog()
logout(bob)
bob = login(bobAccount, bobMain)
run(1)
check(sent({ from = "Ann Main", type = "ANNOUNCE" }) == 0, "an answer to a login waits")
run(5)
check(sent({ from = "Ann Main", type = "ANNOUNCE", target = "Bob Main" }) == 1, "a login is answered with an announcement")
check(sent({ from = "Bob Main", type = "ANNOUNCE", distribution = "WHISPER" }) == 0, "an answer is not answered")

clearLog()
logout(bob)
bob = login(bobAccount, bobMain)
run(1)
logout(bob)
run(10)
check(sent({ from = "Ann Main", type = "ANNOUNCE", target = "Bob Main" }) == 0,
    "a logout cancels the answer waiting for that player")
bob = login(bobAccount, bobMain)
run(10)

world.group = { annMain, bobMain }
ann.ns.settings.scopes.group, bob.ns.settings.scopes.group = true, true
clearLog()
fire(bob, "GROUP_ROSTER_UPDATE")
run(1)
check(sent({ from = "Bob Main", type = "ANNOUNCE", distribution = "PARTY" }) == 1, "joining a group announces to it")
run(5)
check(sent({ from = "Ann Main", type = "ANNOUNCE", target = "Bob Main" }) == 1, "a member answers")
clearLog()
fire(bob, "GROUP_ROSTER_UPDATE")
run(6)
check(sent({ type = "ANNOUNCE" }) == 0, "a change in a group I am already in announces nothing")
world.group = {}
fire(bob, "GROUP_ROSTER_UPDATE")
world.group = { annMain, bobMain }
fire(bob, "GROUP_ROSTER_UPDATE")
run(6)
check(sent({ from = "Bob Main", type = "ANNOUNCE", distribution = "PARTY" }) == 1
    and sent({ from = "Ann Main", type = "ANNOUNCE", target = "Bob Main" }) == 1,
    "a group joined again is announced and answered again")

world.group = {}
fire(bob, "GROUP_ROSTER_UPDATE")
world.group = { annMain, bobMain, eveMain }
eve.ns.settings.scopes.group = true
clearLog()
fire(bob, "GROUP_ROSTER_UPDATE")
fire(eve, "GROUP_ROSTER_UPDATE")
run(6)
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "PARTY" }) == 1
    and sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "WHISPER" }) == 0,
    "two members joining at once: one answer on PARTY")
world.group = {}
ann.ns.settings.scopes.group, bob.ns.settings.scopes.group, eve.ns.settings.scopes.group = false, false, false

-- A new session: Bob answered Eve joining the group, which already reached her with his revision.
logout(bob)
bob = login(bobAccount, bobMain)
run(10)
bob.ns.settings.scopes.whispers = true
clearLog()
whisper(bob, eveMain)
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Main" }) == 1,
    "whispering a player sends my announcement right away")
run(6)
check(sent({ from = "Eve Main", type = "ANNOUNCE", target = "Bob Main" }) == 0,
    "the player I whisper does not answer while they do not allow me")
whisper(bob, eveMain)
run(6)
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Main" }) == 1, "once per revision")
slash(bob, "nick Bobby")
run(30)
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Main" }) == 2,
    "a change of revision goes to the person I whispered this session")
-- Eve whispered Bob more than the whisper window ago: she whispers him again, with her Whispers scope still off.
whisper(eve, bobMain)
eve.ns.settings.scopes.whispers = true
clearLog()
whisper(bob, eveMain)
run(6)
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Main" }) == 1, "a new revision is announced again")
check(sent({ from = "Eve Main", type = "ANNOUNCE", target = "Bob Main" }) == 1,
    "the player I whisper answers once they allow me (they whispered me before)")
whisper(eve, bobMain)
run(6)
check(sent({ from = "Eve Main", type = "ANNOUNCE", target = "Bob Main" }) == 1,
    "their answer already reached me: whispering me sends nothing more")
run(30 * 60)
clearLog()
whisper(bob, eveMain)
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Main" }) == 1,
    "30 minutes after my last announcement, whispering the player announces again")
clearLog()
whisper(bob, annMain)
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Ann Main" }) == 0,
    "whispering a player my guild announcements reach sends nothing")
eve.ns.settings.scopes.whispers = false
clearLog()
whisper(cat, bobMain)
run(6)
check(sent({ from = "Bob Main", target = "Cat Main" }) == 0, "a whisper received sends nothing")

-- The people I whispered this session ------------------------------------------------------------------

clearLog()
levelUp(bob)
run(1)
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Main" }) == 1,
    "a level-up goes to the person I whispered this session")
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Ann Main" }) == 0,
    "not to a person I whispered that my guild announcement reaches")

bob = reload(bob)
run(10)
clearLog()
levelUp(bob)
run(1)
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Main" }) == 1, "a /reload keeps the session's whispers")

logout(bob)
clearLog()
bob = login(bobAccount, bobMain)
run(10)
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Main" }) == 0,
    "the login announcement does not go to the person I whispered in an earlier session")
clearLog()
levelUp(bob)
run(1)
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Main" }) == 0, "nor the next ones")

-- Back 6 minutes later (not a quick relog): the people whispered in the 30 minutes before the logout get the login
-- announcement.
whisper(bob, eveMain)
whisper(bob, annMain)
run(1)
logout(bob)
run(6 * 60)
clearLog()
bob = login(bobAccount, bobMain, "relog")
run(1)
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Main" }) == 1,
    "the login announcement goes to the person whispered just before the logout")
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Ann Main" }) == 0,
    "not to a guild member whispered then, whom the announcement on GUILD reaches before the roster loads")
whisper(bob, eveMain)
run(31 * 60)
logout(bob)
run(6 * 60)
clearLog()
bob = login(bobAccount, bobMain, "relog")
run(1)
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Main" }) == 0,
    "not to one whispered more than 30 minutes before it")
whisper(bob, eveMain)
run(1)
logout(bob)
local bobThird = login(bobAccount, character("Bob Third", "Player-1-0000B003", MAGE), "relog")
run(1)
logout(bobThird)
run(6 * 60)
clearLog()
bob = login(bobAccount, bobMain, "relog")
run(1)
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Main" }) == 0,
    "nor when another character of mine played in between")

-- Eve plays an alt she links, and whispers Bob from it.
local eveAlt = character("Eve Alt", "Player-1-0000E002", PRIEST)
logout(eve)
eve = login(eveAccount, eveAlt)
slash(eve, "link")
eve.ns.settings.scopes.whispers = true
run(30)
whisper(bob, eveMain)
whisper(eve, bobMain)
whisper(bob, eveAlt)
run(30)
check(state(bob, eveAlt.guid) == "confirmed", "Eve's alt, whispered both ways, is confirmed")
clearLog()
levelUp(bob)
run(1)
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Alt" }) == 1
    and sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Main" }) == 0,
    "one announcement per person, to the character I last whispered with")

do
    local whispers = bobAccount.saved.global.whispers
    local mainWhisper, altWhisper = whispers[eveMain.guid], whispers[eveAlt.guid]
    local altSentAt, altReceivedAt = altWhisper.sentAt, altWhisper.receivedAt
    altWhisper.sentAt, altWhisper.receivedAt = mainWhisper.sentAt - 1, nil
    clearLog()
    levelUp(bob)
    run(1)
    check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Main" }) == 1
        and sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Alt" }) == 0,
        "with the main whispered last, the announcement goes to the main")
    altWhisper.sentAt, altWhisper.receivedAt = altSentAt, altReceivedAt

    local altEntry = select(2, bob.ns.People.Find(eveAlt.guid))
    altEntry.state = "listed"
    clearLog()
    levelUp(bob)
    run(1)
    check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Alt" }) == 0
        and sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Main" }) == 1,
        "a character not confirmed is never the one announced to")
    altEntry.state = "confirmed"
end

bobMain.friends = { eveAlt }
fire(bob, "FRIENDLIST_UPDATE")
clearLog()
levelUp(bob)
run(1)
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Alt" }) == 1,
    "a person I whispered who is also my friend gets one announcement")
bobMain.friends = {}
fire(bob, "FRIENDLIST_UPDATE")

clearLog()
fire(bob, "PLAYER_CAMPING")
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Eve Alt" }) == 1, "the logout announcement goes to them too")
bob.env.StaticPopupDialogs.CAMP.OnCancel(nil, nil, "clicked")
run(1)
eve.ns.settings.scopes.whispers = false
bob.ns.settings.scopes.whispers = false
logout(eve)
eve = login(eveAccount, eveMain)
run(10)

-- Players new to my audience -----------------------------------------------------------------------------

-- Whether the last announcement matching the filter wants the receiver's.
local function lastWantsAnnouncement(filter)
    filter.type = "ANNOUNCE"
    for i = #world.log, 1, -1 do
        local entry, match = world.log[i], true
        for k, v in pairs(filter) do
            if entry[k] ~= v then match = false end
        end
        if match then return entry.text:match("^%d+ ANNOUNCE %S+ %d+ %d+ %d (%d)") == "1" end
    end
    return false
end

world.group = { annMain, bobMain }
bob.ns.settings.scopes.group = true
clearLog()
slash(ann, "scope group on")
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "PARTY" }) == 1
    and lastWantsAnnouncement({ from = "Ann Main", distribution = "PARTY" }),
    "turning the Group scope on in a group announces to it right away")
run(6)
check(sent({ from = "Bob Main", type = "ANNOUNCE", target = "Ann Main" }) == 1, "and the members answer")
clearLog()
slash(ann, "scope group on")
run(6)
check(sent({ type = "ANNOUNCE" }) == 0, "a scope already on sends nothing")
world.group = {}
slash(ann, "scope group off")
bob.ns.settings.scopes.group = false
clearLog()
slash(ann, "scope group on")
run(6)
check(sent({ from = "Ann Main" }) == 0, "outside a group, turning the Group scope on sends nothing")
slash(ann, "scope group off")

-- The settings are open: sending is locked.
world.group = { annMain, bobMain }
bob.ns.settings.scopes.group = true
ann.ns.Protocol.LockSending()
clearLog()
slash(ann, "scope group on")
slash(ann, "scope group off")
slash(ann, "scope group on")
run(6)
check(sent({ from = "Ann Main", type = "ANNOUNCE" }) == 0, "while sending is locked, a scope turned on waits")
ann.ns.Protocol.UnlockSending()
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "PARTY" }) == 1,
    "released, the scopes still on are announced, once")
slash(ann, "scope group off")
ann.ns.Protocol.LockSending()
slash(ann, "scope group on")
slash(ann, "scope group off")
clearLog()
ann.ns.Protocol.UnlockSending()
run(6)
check(sent({ from = "Ann Main" }) == 0, "a scope turned off again before the release announces nothing")
world.group = {}
bob.ns.settings.scopes.group = false

clearLog()
whisper(ann, eveMain)
slash(ann, "scope whispers on")
run(6)
check(sent({ from = "Ann Main" }) == 0, "turning the Whispers scope on sends nothing, even to a player whispered before")
slash(ann, "scope whispers off")

slash(ann, "scope friends off")
clearLog()
slash(ann, "scope friends on")
check(sent({ from = "Ann Main", type = "ANNOUNCE", target = "Dan Main" }) == 1
    and lastWantsAnnouncement({ from = "Ann Main", target = "Dan Main" }),
    "turning the Friends scope on announces to an online friend outside the guild")
check(sent({ from = "Ann Main", type = "ANNOUNCE", target = "Bob Main" }) == 0, "not to a friend the guild reaches")

clearLog()
annMain.friends = { danMain, bobMain, eveMain }
fire(ann, "FRIENDLIST_UPDATE")
check(sent({ from = "Ann Main", type = "ANNOUNCE", target = "Eve Main" }) == 1
    and sent({ from = "Ann Main", type = "ANNOUNCE" }) == 1, "a friend added gets my announcement, the others nothing")
fire(ann, "FRIENDLIST_UPDATE")
check(sent({ from = "Ann Main", type = "ANNOUNCE" }) == 1, "a friend list update without a friend added sends nothing")
annMain.friends = { danMain, bobMain }
fire(ann, "FRIENDLIST_UPDATE")
ann.ns.settings.scopes.friends = false
annMain.friends = { danMain, bobMain, eveMain }
fire(ann, "FRIENDLIST_UPDATE")
check(sent({ from = "Ann Main", type = "ANNOUNCE" }) == 1, "a friend added sends nothing with the Friends scope off")
annMain.friends = { danMain, bobMain }
fire(ann, "FRIENDLIST_UPDATE")
ann.ns.settings.scopes.friends = true
run(6)

slash(bob, "scope guild off")
run(30)
clearLog()
slash(bob, "scope guild on")
run(10)
check(sent({ from = "Bob Main", type = "ANNOUNCE" }) == 0, "turning the Guild scope on waits, as any change of revision")
run(6)
check(sent({ from = "Bob Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1
    and lastWantsAnnouncement({ from = "Bob Main", distribution = "GUILD" }),
    "then its announcement on the guild wants the members' back")
run(6)
check(sent({ from = "Ann Main", type = "ANNOUNCE", target = "Bob Main" }) == 1, "and they answer")
clearLog()
slash(bob, "nick Bob Again")
run(30)
check(sent({ from = "Bob Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1
    and not lastWantsAnnouncement({ from = "Bob Main", distribution = "GUILD" }),
    "the next change of revision does not")

-- Until her next login, Eve's messages on GUILD reach no one: what would go on GUILD goes to each online member.
eveMain.guild, eve.joinedGuild = GUILD, true
clearLog()
fire(eve, "PLAYER_GUILD_UPDATE", "player")
fire(eve, "PLAYER_GUILD_UPDATE", "player")
check(sent({ from = "Eve Main" }) == 0, "joining a guild waits for its roster, through more guild updates")
run(1)
check(sent({ from = "Eve Main", type = "ANNOUNCE", distribution = "WHISPER" }) == 3
    and sent({ from = "Eve Main", distribution = "GUILD" }) == 0
    and lastWantsAnnouncement({ from = "Eve Main", distribution = "WHISPER" }),
    "then announces to each online member, wanting theirs back")
do
    local whisperedMembers = 0
    for _, member in ipairs(guildMembers(GUILD)) do
        if eve.ns.Protocol.WhisperedRecently(member.name) then whisperedMembers = whisperedMembers + 1 end
    end
    check(whisperedMembers == 3 and not eve.ns.Protocol.WhisperedRecently("Nobody Main"),
        "the game's line for a member not playing would be hidden: just whispered")
end
run(6)
check(sent({ type = "ANNOUNCE", target = "Eve Main" }) == 3, "and the members answer")
clearLog()
fire(eve, "PLAYER_GUILD_UPDATE", "player")
run(6)
check(sent({ from = "Eve Main" }) == 0, "a guild update while already in it sends nothing")
slash(eve, "scope guild off")
run(30)
clearLog()
slash(eve, "scope guild on")
run(16)
check(sent({ from = "Eve Main", type = "ANNOUNCE", distribution = "WHISPER" }) == 3
    and sent({ from = "Eve Main", distribution = "GUILD" }) == 0
    and lastWantsAnnouncement({ from = "Eve Main", distribution = "WHISPER" }),
    "a change of revision in that session goes to each online member too")
run(30)
check(sent({ from = "Eve Main", type = "REC" }) > 0 and sent({ from = "Eve Main", distribution = "GUILD" }) == 0,
    "and so do the RECs answering their GETs")

-- A /reload does not end it: the game still drops her messages on GUILD.
clearLog()
eve = reload(eve)
eve.joinedGuild = true
run(6)
logout(eve)
check(sent({ from = "Eve Main", type = "ANNOUNCE", distribution = "WHISPER" }) == 3
    and sent({ from = "Eve Main", distribution = "GUILD" }) == 0,
    "after a /reload, the logout announcement still goes to each online member")

-- After her next login, Eve sends on GUILD again. The members' rosters list her only once the roster each one
-- requests comes back, 60 seconds later.
local membersBeforeEve = {}
for _, member in ipairs(guildMembers(GUILD)) do
    local session = online(member.name)
    if session then
        session.rosterUnlisted, session.rosterDelay = { ["Eve Main"] = true }, 60
        membersBeforeEve[#membersBeforeEve + 1] = session
    end
end
clearLog()
eve = login(eveAccount, eveMain)
check(sent({ from = "Eve Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1, "the next login announces on GUILD")
run(6)
check(sent({ type = "ANNOUNCE", target = "Eve Main" }) == 3,
    "members whose roster does not list a member yet answer its announcement on the guild")
check(not membersBeforeEve[1].env.C_GuildInfo.MemberExistsByName("Eve Main"), "before their roster lists her")
run(60)
local listed = true
for _, session in ipairs(membersBeforeEve) do
    if not session.env.C_GuildInfo.MemberExistsByName("Eve Main") then listed = false end
    session.rosterDelay = nil
end
check(listed, "the announcement requested their roster, which now lists her")
eveMain.guild = nil
fire(eve, "PLAYER_GUILD_UPDATE", "player")

-- Logging out -----------------------------------------------------------------------------------------

-- Whether Ann's last announcement answers a GET.
local function lastAcceptsGet()
    for i = #world.log, 1, -1 do
        local entry = world.log[i]
        if entry.from == "Ann Main" and entry.type == "ANNOUNCE" then
            return entry.text:match("^%d+ ANNOUNCE %S+ %d+ %d+ (%d)") == "1"
        end
    end
    return false
end

world.group = { annMain, bobMain }
ann.ns.settings.scopes.group = true
run(40)
clearLog()
fire(ann, "PLAYER_CAMPING")
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "PARTY" }) == 1 and not lastAcceptsGet(),
    "the logout countdown announces my logout right away")
ann.env.StaticPopupDialogs.CAMP.OnCancel(nil, nil, "clicked")
run(1)
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "PARTY" }) == 1, "a canceled logout sends nothing")
clearLog()
fire(ann, "PLAYER_QUITING")
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "PARTY" }) == 1,
    "after a canceled logout, the next one is announced again")
ann.env.StaticPopupDialogs.QUIT.OnHide({ timeleft = 12 })
run(1)
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "PARTY" }) == 1, "a canceled quit sends nothing")
clearLog()
fire(ann, "PLAYER_CAMPING")
ann.env.StaticPopupDialogs.CAMP.OnCancel(nil, nil, "timeout")
logout(ann)
run(1)
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "PARTY" }) == 1,
    "a countdown that runs out announces my logout once, PLAYER_LOGOUT not again")
ann = login(annAccount, annMain)
run(40)
clearLog()
ann.env.Logout()
check(sent({ from = "Ann Main", type = "ANNOUNCE" }) == 0, "a logout outside a rested area waits for the countdown")
annMain.resting, annMain.inCombat = true, true
ann.env.Logout()
check(sent({ from = "Ann Main", type = "ANNOUNCE" }) == 0, "a logout in combat announces nothing")
annMain.inCombat = false
ann.env.Quit()
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "PARTY" }) == 1 and not lastAcceptsGet(),
    "an immediate quit while resting announces my logout")
annMain.resting = false
ann.env.StaticPopupDialogs.QUIT.OnHide({ timeleft = 12 })
world.group = {}
ann.ns.settings.scopes.group = false

-- Anonymous characters ---------------------------------------------------------------------------------

-- Dan never linked a character: whatever arrives is ignored.
danMain.friends = { annMain }
fire(dan, "FRIENDLIST_UPDATE")
ann.ns.Protocol:SendCommMessage("WhosWho", ann.ns.Codec.RecordUpdate(ann.ns.Identity.SignedRecord(true)), "WHISPER", "Dan Main")
run(1)
check(dan.ns.People.Get(ann.ns.Identity.Id()) == nil, "without any linked character, a REC is not stored")
-- Dan held Ann's identity from before, as after a Forget me.
local annBefore = ann.ns.Identity.SignedRecord(true)
dan.ns.People.Accept(annBefore)
slash(ann, "nick Ann For Dan")
run(30)
ann.ns.Protocol:SendCommMessage("WhosWho", ann.ns.Codec.RecordUpdate(ann.ns.Identity.SignedRecord(true)), "WHISPER", "Dan Main")
run(1)
check(dan.ns.People.Get(ann.ns.Identity.Id()).signedRecord.rev == annBefore.rev,
    "nor a newer revision of an identity held from before")
levelUp(ann)
run(1)
check(select(2, dan.ns.People.Find(annMain.guid)).state == "listed", "nor a confirmation")
danMain.friends = {}
fire(dan, "FRIENDLIST_UPDATE")

-- Bob plays an alt he never linked, in the guild where his main is linked.
local bobAlt = character("Bob Alt", "Player-1-0000B002", ROGUE, GUILD)
local fayAccount = account("Fay")
local fayMain = character("Fay Main", "Player-1-0000F001", PRIEST, GUILD)
logout(bob)
local bobAltSession = login(bobAccount, bobAlt)
run(10)
local fay = login(fayAccount, fayMain)
slash(fay, "link")
run(30)
local fayId = fay.ns.Identity.Id()
check(sent({ from = "Bob Alt", type = "GET" }) == 0, "an anonymous character asks for no record")

clearLog()
slash(ann, "nick Ann Anonymous")
run(30)
check(sent({ from = "Bob Alt" }) == 0, "nor for a newer revision of an identity it holds")
local annSigned = ann.ns.Identity.SignedRecord(true)
ann.ns.Protocol:SendCommMessage("WhosWho", ann.ns.Codec.RecordUpdate(annSigned), "GUILD")
run(1)
check(bobAltSession.ns.People.Nickname(ann.ns.Identity.Id()) == "Ann Anonymous",
    "it stores a newer revision of an identity it holds that passes")

-- Fay's REC on the guild, answering the others' GETs, already reached Bob's alt.
bobAltSession.ns.People.Forget(fayId)
world.group = { bobAlt, fayMain }
bobAltSession.ns.settings.scopes.group = true
fay.ns.Protocol:SendCommMessage("WhosWho", fay.ns.Codec.RecordUpdate(fay.ns.Identity.SignedRecord(true)), "PARTY")
run(1)
check(bobAltSession.ns.People.Get(fayId) == nil, "never a new identity from the group")
fay.ns.Protocol:SendCommMessage("WhosWho", fay.ns.Codec.RecordUpdate(fay.ns.Identity.SignedRecord(true)), "GUILD")
run(1)
check(bobAltSession.ns.People.Get(fayId) ~= nil, "a new identity from the guild where one of my characters is linked")
world.group = {}
bobAltSession.ns.settings.scopes.group = false

clearLog()
fay.ns.Protocol:SendCommMessage("WhosWho", "2 GET " .. bobAltSession.ns.Identity.Id(), "WHISPER", "Bob Alt")
run(10)
check(sent({ from = "Bob Alt", type = "REC" }) == 0, "an anonymous character answers no GET")

clearLog()
slash(bobAltSession, "link")
run(30)
check(sent({ from = "Bob Alt", type = "ANNOUNCE", distribution = "GUILD" }) == 1
    and lastWantsAnnouncement({ from = "Bob Alt", distribution = "GUILD" }),
    "linking the character I play, anonymous at login, asks for everyone's announcement")
check(sent({ type = "ANNOUNCE", target = "Bob Alt" }) >= 2, "and the guild members answer")
clearLog()
slash(bobAltSession, "nick Bob Again Again")
run(30)
check(sent({ from = "Bob Alt", type = "ANNOUNCE", distribution = "GUILD" }) == 1
    and not lastWantsAnnouncement({ from = "Bob Alt", distribution = "GUILD" }), "only that first announcement")
run(40)
clearLog()
fay.ns.Protocol:SendCommMessage("WhosWho", "2 GET " .. bobAltSession.ns.Identity.Id(), "WHISPER", "Bob Alt")
run(1)
slash(bobAltSession, "unlink")
run(30)
check(sent({ from = "Bob Alt", type = "REC" }) == 0, "a GET still waiting when I unlink the character I play gets no answer")
logout(fay)
logout(bobAltSession)
bob = login(bobAccount, bobMain)
run(10)

-- Last seen from what the game shows ---------------------------------------------------------------------

do
    local People, ruleset = bob.ns.People, bob.ns.Identity.Ruleset(bobMain.guid)
    -- Gil, in the guild, never logged in this test, and Hal, outside it: two people Bob links himself.
    local gilMain = character("Gil Main", "Player-1-00007001", WARRIOR, GUILD)
    local halMain = character("Hal Main", "Player-1-00007002", MAGE)
    People.Create(gilMain.guid, { name = gilMain.name, ruleset = ruleset, classID = WARRIOR })
    People.Create(halMain.guid, { name = halMain.name, ruleset = ruleset, classID = MAGE })
    local function lastSeen(c) return select(2, People.Find(c.guid)).lastSeen end

    select(2, People.Find(annMain.guid)).lastSeen = 1
    gilMain.level = 42
    fire(bob, "GUILD_ROSTER_UPDATE")
    check(lastSeen(annMain) == world.clock, "a guild member online is seen now")
    check(lastSeen(gilMain) == nil and select(2, People.Find(gilMain.guid)).level == 42,
        "an offline guild member gets its level from the roster, and no last seen time")

    local hal = login(account("Hal"), halMain)
    run(1)
    check(lastSeen(halMain) == nil, "a character Bob doesn't share with stays unseen")
    whisper(hal, bobMain)
    check(lastSeen(halMain) == world.clock, "a whisper received is seen now")
    run(60)
    world.group = { bobMain, halMain }
    fire(bob, "GROUP_ROSTER_UPDATE")
    check(lastSeen(halMain) == world.clock, "so is a connected group member")
    world.group = {}
    fire(bob, "GROUP_ROSTER_UPDATE")
    run(60)
    bobMain.friends = { halMain }
    fire(bob, "FRIENDLIST_UPDATE")
    check(lastSeen(halMain) == world.clock, "and an online friend")
    bobMain.friends = {}
    fire(bob, "FRIENDLIST_UPDATE")
    logout(hal)
end

-- A removal reaching a player met in a group -------------------------------------------------------------

local gusAccount = account("Gus")
local gusMain = character("Gus Main", "Player-1-00006001", WARRIOR)
local gus = login(gusAccount, gusMain)
slash(gus, "link")
gus.ns.settings.scopes.group, gus.ns.settings.scopes.whispers = true, true
eve.ns.settings.scopes.group = true
world.group = { gusMain, eveMain }
fire(gus, "GROUP_ROSTER_UPDATE")
fire(eve, "GROUP_ROSTER_UPDATE")
run(30)
check(holderId(eve, gusMain.guid) == gus.ns.Identity.Id(), "Eve met Gus in a group")
world.group = {}
fire(gus, "GROUP_ROSTER_UPDATE")
logout(eve)
slash(gus, "unlink")
run(30)
eve = login(eveAccount, eveMain)
run(10)
check(eve.ns.People.Exists(gusMain.guid), "Eve, offline at the removal and in no guild or friend list with Gus, still holds it")

clearLog()
whisper(gus, eveMain)
run(1)
check(sent({ from = "Gus Main", type = "NOID", target = "Eve Main" }) == 1, "whispering a player sends NOID")
check(not eve.ns.People.Exists(gusMain.guid), "and the player drops the character")
whisper(gus, eveMain)
run(1)
check(sent({ from = "Gus Main", type = "NOID" }) == 1, "once per session")

clearLog()
world.group = { gusMain, eveMain }
fire(gus, "GROUP_ROSTER_UPDATE")
run(1)
check(sent({ from = "Gus Main", type = "NOID", distribution = "PARTY" }) == 1, "joining a group sends NOID to it")
fire(eve, "GROUP_ROSTER_UPDATE")
run(6)
check(sent({ from = "Gus Main", type = "NOID", target = "Eve Main" }) == 1,
    "and so does the answer to a member joining, even without any linked character")
check(sent({ from = "Gus Main", type = "ANNOUNCE" }) == 0, "never an announcement")

-- Gus logs in on the character he unlinked, changes his identity from it, then links it again.
logout(gus)
gus = login(gusAccount, gusMain)
run(10)
slash(gus, "nick Gus Again")
run(30)
clearLog()
slash(gus, "link")
run(30)
check(sent({ from = "Gus Main", type = "ANNOUNCE", distribution = "PARTY" }) == 1
    and lastWantsAnnouncement({ from = "Gus Main", distribution = "PARTY" }),
    "a NOID sent meanwhile does not use up the request for everyone's announcement")
world.group = {}
eve.ns.settings.scopes.group = false
logout(gus)

-- A quick relog ----------------------------------------------------------------------------------------

clearLog()
ann = reload(ann)
run(1)
check(sent({ from = "Ann Main", type = "ANNOUNCE" }) == 0, "a /reload announces nothing, at logout nor at login")
logout(ann)
clearLog()
ann = login(annAccount, annMain, "relog")
run(1)
check(sent({ from = "Ann Main", type = "ANNOUNCE" }) == 0, "nor a login of the same character within 5 minutes")
logout(ann)
run(5 * 60)
clearLog()
ann = login(annAccount, annMain, "relog")
run(1)
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1, "5 minutes later, the login announces")

-- Ann Alt, linked again, announces the same revision as Ann Main.
logout(ann)
local annAltSession = login(annAccount, annAlt, "relog")
slash(annAltSession, "link")
run(30)
logout(annAltSession)
clearLog()
ann = login(annAccount, annMain, "relog")
run(1)
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1,
    "after another character's session, the login announces, even at the same revision")

slash(ann, "nick Ann Quick")
run(1)
logout(ann)
clearLog()
ann = login(annAccount, annMain, "relog")
run(1)
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1,
    "a change of revision not announced before the logout is announced at login")
run(30)

slash(ann, "nick Ann Owed")
-- The change is announced at 15 seconds, and a GET arrives; the REC would leave 5 seconds later.
run(16)
logout(ann)
clearLog()
ann = login(annAccount, annMain, "relog")
run(1)
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1,
    "a REC still owed at logout: the next login announces again, even right after")
run(10)
check(bob.ns.People.Nickname(annId) == "Ann Owed", "and the requester, who dropped its GET at my logout, gets the record")

slash(ann, "nick Ann Leaving")
run(1)
fire(ann, "PLAYER_CAMPING")
clearLog()
logout(bob)
bob = login(bobAccount, bobMain)
run(20)
check(sent({ from = "Ann Main" }) == 0,
    "after my logout announcement, nothing else goes out: neither the change's announcement nor an answer to a login")
logout(ann)
clearLog()
ann = login(annAccount, annMain, "relog")
run(10)
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1
    and bob.ns.People.Nickname(annId) == "Ann Leaving", "the next login announces it, even right after")

slash(ann, "nick Ann Staying")
run(1)
fire(ann, "PLAYER_CAMPING")
ann.env.StaticPopupDialogs.CAMP.OnCancel(nil, nil, "clicked")
clearLog()
run(30)
check(sent({ from = "Ann Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1
    and bob.ns.People.Nickname(annId) == "Ann Staying", "a canceled logout lets the change's announcement go out")

-- Guild settings ---------------------------------------------------------------------------------------

-- A guild of its own: Hal is an officer (rank index 1), Ivy and Joe are members (rank index 3).
local GUILD2 = 31000001
local halAccount, ivyAccount, joeAccount = account("Hal"), account("Ivy"), account("Joe")
local halMain = character("Hal Main", "Player-1-0000F101", MAGE, GUILD2)
local ivyMain = character("Ivy Main", "Player-1-0000F201", PRIEST, GUILD2)
local joeMain = character("Joe Main", "Player-1-0000F301", ROGUE, GUILD2)
halMain.rankIndex, ivyMain.rankIndex, joeMain.rankIndex = 1, 3, 3
local hal = login(halAccount, halMain)
slash(hal, "link")
local ivy = login(ivyAccount, ivyMain)
slash(ivy, "link")
run(60)
check(state(ivy, halMain.guid) == "confirmed", "Ivy knows Hal")

clearLog()
hal.ns.Protocol.ChangeGuildSettings({ enable = true, enforceLinking = false })
run(1)
check(sent({ from = "Hal Main", type = "GSET" }) == 0, "a change of the guild settings waits for the ones that follow")
run(5)
check(sent({ from = "Hal Main", type = "GSET", distribution = "GUILD" }) == 1, "then goes to the guild")
check(ivy.ns.GuildSettings.Get(GUILD2).enable, "a member takes the settings an officer signed")

clearLog()
local joe = login(joeAccount, joeMain)
slash(joe, "link")
run(60)
check(sent({ from = "Joe Main", type = "GSGET" }) == 1, "a member joining later asks one member for the settings")
check(state(joe, halMain.guid) == "confirmed", "the officer's whispered answer confirms him: he is in the roster")
check(joe.ns.GuildSettings.Get(GUILD2).enable and joe.ns.GuildSettings.Revision(GUILD2) == hal.ns.GuildSettings.Revision(GUILD2),
    "and the settings, verified before his record came, are taken once it confirms him")

clearLog()
ivy.ns.Protocol.ChangeGuildSettings({ enable = false, enforceLinking = false })
run(10)
check(sent({ from = "Ivy Main", type = "GSET" }) == 0 and ivy.ns.GuildSettings.Get(GUILD2).enable,
    "a member below the officers signs no settings")
-- A modified client signs them anyway.
local ivyRecord = ivy.ns.GuildSettings.Change(GUILD2, { enable = false, enforceLinking = false }, ivyMain.guid, SERVER_TIME_START + world.clock)
ivy.ns.Protocol:SendCommMessage("WhosWho", ivy.ns.Codec.GuildSettingsUpdate(ivyRecord), "GUILD")
run(10)
check(hal.ns.GuildSettings.Get(GUILD2).enable and joe.ns.GuildSettings.Get(GUILD2).enable,
    "settings signed by a member below the officers are refused")
clearLog()
levelUp(ivy)
run(10)
check(sent({ type = "GSGET", target = "Ivy Main" }) == 0, "and their revision is never asked for")

-- Guild lists: Who's Who is enabled for the guild.
local function listHash(session)
    local guid = session.character.guid
    local GuildList = session.ns.GuildList
    return GuildList.Hash(GuildList.Entries(GUILD2, session.ns.Identity.Ruleset(guid)), GuildList.GuildRecordEntries(GUILD2))
end
check(listHash(hal) == listHash(ivy) and listHash(ivy) == listHash(joe), "members who know each other hold the same list")

-- Kim joins the guild's lists while Ivy is offline: Hal, an officer, relays Ivy's identity to her.
local kimAccount, leaAccount = account("Kim"), account("Lea")
local kimMain = character("Kim Main", "Player-1-0000F401", WARRIOR, GUILD2)
local leaMain = character("Lea Main", "Player-1-0000F501", MAGE, GUILD2)
kimMain.rankIndex, leaMain.rankIndex = 3, 3
logout(ivy)
clearLog()
local kim = login(kimAccount, kimMain)
slash(kim, "link")
run(60)
check(sent({ from = "Kim Main", type = "GLGET" }) == 1 and sent({ from = "Kim Main", type = "GLGET", target = "Hal Main" }) == 1,
    "a member whose list is older asks one member for its list, an officer when one holds it")
check(sent({ from = "Hal Main", type = "GLIST", target = "Kim Main" }) == 1, "the officer answers by whisper")
check(state(kim, ivyMain.guid) == "relayed" and holderId(kim, ivyMain.guid) == ivy.ns.Identity.Id(),
    "an identity she didn't hold comes from the officer, listed by the guild")
check(select(2, kim.ns.People.Find(ivyMain.guid)).level == ivyMain.level
    and select(2, kim.ns.People.Find(ivyMain.guid)).lastSeen == nil,
    "with its level from the roster, and no last seen time: she never saw it")
check(listHash(kim) == listHash(hal), "and her list is then the officer's")

-- Lea joins too, then forgets Ivy's identity: Kim, below the officers, cannot pass it back to her; Hal can.
local lea = login(leaAccount, leaMain)
slash(lea, "link")
run(60)
local ivyId = ivy.ns.Identity.Id()
check(state(lea, ivyMain.guid) == "relayed", "another member joining gets it the same way")
lea.ns.People.Forget(ivyId)
local ivyRecordText = kim.ns.Codec.RecordUpdate(kim.ns.People.Get(ivyId).signedRecord)
kim.ns.Protocol:SendCommMessage("WhosWho", ivyRecordText, "WHISPER", "Lea Main")
run(5)
check(lea.ns.People.Get(ivyId) == nil, "an identity she doesn't hold, relayed by a member below the officers, is refused")
hal.ns.Protocol:SendCommMessage("WhosWho", ivyRecordText, "WHISPER", "Lea Main")
run(5)
check(state(lea, ivyMain.guid) == "relayed", "and taken from an officer")

-- Hal turns Who's Who off for the guild, then on again.
hal.ns.Protocol.ChangeGuildSettings({ enable = false, enforceLinking = false })
run(10)
check(not kim.ns.GuildSettings.Get(GUILD2).enable, "turned off for the guild")
clearLog()
hal.ns.Protocol.ChangeGuildSettings({ enable = true, enforceLinking = false })
run(10)
check(sent({ from = "Hal Main", type = "GSET", distribution = "GUILD" }) == 1
    and sent({ from = "Hal Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1
    and not lastWantsAnnouncement({ from = "Hal Main", distribution = "GUILD" }),
    "turning it on sends the settings, then one announcement that asks for none back")
check(sent({ type = "ANNOUNCE", target = "Hal Main" }) == 0 and sent({ type = "GLGET" }) == 0,
    "members holding the officer's list send nothing")

-- Guild records: what an officer links spreads to the members through the guild lists.
local maxMain = character("Max Main", "Player-1-0000F601", WARRIOR, GUILD2)
maxMain.rankIndex = 3
local MAX = "G000000000000f601"
local guildRecordRev = SERVER_TIME_START + world.clock
local function guildRecordBy(session, characters, clubId)
    local ruleset = session.ns.Identity.Ruleset(session.character.guid)
    local chars = {}
    for _, c in ipairs(characters) do chars[c.guid] = { name = c.name, ruleset = ruleset, classID = c.classID } end
    guildRecordRev = guildRecordRev + 1
    local record = {
        v = session.ns.GuildRecord.VERSION, guild = clubId or GUILD2, id = MAX, main = characters[1].guid, chars = chars,
        signer = session.ns.Identity.Id(), signerGuid = session.character.guid, rev = guildRecordRev,
    }
    record.sig = session.ns.Identity.Sign(session.ns.GuildRecord.Canonical(record))
    return record
end
check(hal.ns.GuildRecord.Accept(guildRecordBy(hal, { maxMain }), 1) == "accepted" and state(hal, maxMain.guid) == "guild",
    "an officer holds the guild's record of a member without Who's Who")
logout(kim)
clearLog()
kim = login(kimAccount, kimMain)
run(60)
check(sent({ from = "Kim Main", type = "GIGET" }) == 1 and sent({ type = "GIREC", target = "Kim Main" }) == 1,
    "a member taking a list asks one holder for the guild's records it lacks")
check(holderId(kim, maxMain.guid) == MAX and state(kim, maxMain.guid) == "guild" and kim.ns.People.Nickname(MAX) == "Max Main",
    "and holds the guild identity, its character linked by the guild")

local joeRecord = guildRecordBy(joe, { maxMain, kimMain })
joe.ns.Protocol:SendCommMessage("WhosWho", joe.ns.Codec.GuildRecordUpdate(joeRecord), "GUILD")
run(10)
check(kim.ns.GuildRecord.Held(GUILD2, MAX).signer == hal.ns.Identity.Id() and holderId(kim, kimMain.guid) == nil,
    "a guild record signed by a member below the trusted rank is refused")
hal.ns.Protocol:SendCommMessage("WhosWho", hal.ns.Codec.GuildRecordUpdate(guildRecordBy(hal, { maxMain }, 31000099)), "GUILD")
run(10)
check(kim.ns.GuildRecord.Held(31000099, MAX) == nil, "and one about another guild is dropped")

-- A record signed by an officer Kim never confirmed: refused from a member below the trusted rank, asked for again from
-- the first officer offering the guild's list.
local odoMain = character("Odo Main", "Player-1-0000F801", PRIEST, GUILD2)
odoMain.rankIndex = 1
local odo = login(account("Odo"), odoMain)
run(5)
local odoRecord = guildRecordBy(odo, { maxMain })
logout(odo)
hal.ns.GuildRecord.Accept(odoRecord, 1, true)
clearLog()
joe.ns.Protocol:SendCommMessage("WhosWho", joe.ns.Codec.GuildRecordUpdate(odoRecord), "GUILD")
run(10)
check(kim.ns.GuildRecord.Held(GUILD2, MAX).rev < odoRecord.rev,
    "a guild record whose signer I haven't confirmed, from a member below the trusted rank, is refused")
hal.ns.Protocol.AnnounceLevel(60)
run(10)
check(sent({ from = "Kim Main", type = "GIGET", target = "Hal Main" }) == 1
    and kim.ns.GuildRecord.Held(GUILD2, MAX).rev == odoRecord.rev,
    "it is asked for from the first officer offering the guild's list, and taken from it")

-- An officer's changes, sent at once to the guild.
local roxMain = character("Rox Main", "Player-1-0000F701", MAGE, GUILD2)
roxMain.rankIndex = 3
local GR, halRuleset = hal.ns.GuildRecord, hal.ns.Identity.Ruleset(halMain.guid)
local function sendForGuild(signedRecord)
    clearLog()
    hal.ns.Protocol.SendGuildRecord(signedRecord)
    run(10)
end
check(hal.ns.Protocol.CanChangeGuildRecords() and not joe.ns.Protocol.CanChangeGuildRecords(),
    "the guild master and the officers change the guild's records, not the other members")
sendForGuild(GR.Link(GUILD2, MAX, roxMain.guid, { name = roxMain.name, ruleset = halRuleset, classID = roxMain.classID }))
check(sent({ from = "Hal Main", type = "GIREC", distribution = "GUILD" }) == 1 and holderId(kim, roxMain.guid) == MAX
    and state(kim, roxMain.guid) == "guild", "a character the officer links reaches the members in one GIREC on GUILD")
check(not GR.CanUnlink(GUILD2, MAX, maxMain.guid) and GR.CanUnlink(GUILD2, MAX, roxMain.guid),
    "a guild identity's main can't be unlinked while it has other characters")
sendForGuild(GR.SetMain(GUILD2, MAX, roxMain.guid))
check(kim.ns.People.Get(MAX).main == roxMain.guid, "its main changed for the guild")
sendForGuild(GR.Rename(GUILD2, MAX, "Maxou"))
check(kim.ns.People.Nickname(MAX) == "Maxou", "its nickname for the guild")
sendForGuild(GR.Unlink(GUILD2, MAX, { maxMain.guid }))
check(holderId(kim, maxMain.guid) == nil and holderId(kim, roxMain.guid) == MAX, "a character unlinked for the guild")
local newId = GR.NewGuildIdentityId(maxMain.guid)
sendForGuild(GR.Link(GUILD2, newId, maxMain.guid, { name = maxMain.name, ruleset = halRuleset, classID = maxMain.classID }))
check(holderId(kim, maxMain.guid) == newId and kim.ns.People.Get(newId).main == maxMain.guid,
    "a new guild identity, its first character its main")
sendForGuild(GR.Remove(GUILD2, MAX))
check(kim.ns.People.Get(MAX) == nil and holderId(kim, roxMain.guid) == nil and holderId(kim, maxMain.guid) == newId,
    "a guild identity removed for the guild, the others stay")
local newerId = "G0000000000000d01"
sendForGuild(GR.Link(GUILD2, newerId, maxMain.guid, { name = maxMain.name, ruleset = halRuleset, classID = maxMain.classID }))
check(holderId(kim, maxMain.guid) == newerId and sent({ from = "Hal Main", type = "GIREC", distribution = "GUILD" }) == 2
    and kim.ns.People.Get(newId) == nil and next(kim.ns.GuildRecord.Held(GUILD2, newId).chars) == nil
    and next(hal.ns.GuildRecord.LinkedByNewer(GUILD2)) == nil,
    "a newer guild identity takes the character; the officer removes the older one, left with nothing, for everyone")
local pipMain = character("Pip Main", "Player-1-0000F801", ROGUE, GUILD2)
pipMain.rankIndex = 3
local keptId, takingId = "G0000000000000d02", "G0000000000000d03"
local function linkFor(id, c) return GR.Link(GUILD2, id, c.guid, { name = c.name, ruleset = halRuleset, classID = c.classID }) end
clearLog()
hal.ns.Protocol.SendGuildRecord(linkFor(keptId, roxMain))
hal.ns.Protocol.SendGuildRecord(linkFor(keptId, pipMain))
run(1)
check(sent({ from = "Hal Main", type = "GIREC" }) == 0, "an officer's changes wait for the ones that follow")
run(9)
check(sent({ from = "Hal Main", type = "GIREC" }) == 1 and holderId(kim, pipMain.guid) == keptId,
    "then the record changed goes out once, at its latest revision")
sendForGuild(linkFor(takingId, roxMain))
check(holderId(kim, roxMain.guid) == takingId and holderId(kim, pipMain.guid) == keptId
    and kim.ns.People.Get(keptId).main == pipMain.guid and not kim.ns.GuildRecord.Held(GUILD2, keptId).chars[roxMain.guid],
    "an older guild identity loses only the character a newer one takes, its main then its other character")
clearLog()
roxMain.guild = nil
fire(hal, "GUILD_ROSTER_UPDATE")
run(10)
check(sent({ from = "Hal Main", type = "GIREC", distribution = "GUILD" }) == 1
    and next(kim.ns.GuildRecord.Held(GUILD2, takingId).chars) == nil and holderId(kim, roxMain.guid) == nil,
    "a character that left the guild is unlinked by the officer, for everyone")
clearLog()
fire(hal, "GUILD_ROSTER_UPDATE")
run(10)
check(sent({ from = "Hal Main", type = "GIREC" }) == 0, "a roster with the same members changes nothing")

-- A player's own record declares characters of guild identities.
local pixAccount = account("Pix")
local pixMain = character("Pix Main", "Player-1-0000F901", MAGE, GUILD2)
local pixAlt = character("Pix Alt", "Player-1-0000F902", PRIEST, GUILD2)
local nooMain = character("Noo Main", "Player-1-0000FA01", WARRIOR, GUILD2)
pixMain.rankIndex, pixAlt.rankIndex, nooMain.rankIndex = 3, 3, 3
local wholeId, partId = "G0000000000000e01", "G0000000000000e02"
sendForGuild(linkFor(wholeId, pixMain))
sendForGuild(linkFor(partId, nooMain))
sendForGuild(linkFor(partId, pixAlt))
local pix = login(pixAccount, pixMain)
slash(pix, "link")
run(60)
logout(pix)
pix = login(pixAccount, pixAlt, "relog")
slash(pix, "link")
run(60)
local pixId = pix.ns.Identity.Id()
check(holderId(kim, pixMain.guid) == pixId and holderId(kim, pixAlt.guid) == pixId and kim.ns.People.Get(wholeId) == nil
    and next(kim.ns.GuildRecord.Held(GUILD2, wholeId).chars) == nil,
    "a guild identity whose characters a player's own record all declares is removed by the officer, for everyone")
check(holderId(kim, nooMain.guid) == partId and hal.ns.GuildRecord.ClaimedByPlayers(GUILD2)[partId][pixAlt.guid] == pixId,
    "one with only some of them waits for an officer's answer")
local moved, removed = GR.MoveTo(GUILD2, partId, pixId)
clearLog()
hal.ns.Protocol.SendGuildRecord(moved)
hal.ns.Protocol.SendGuildRecord(removed)
run(10)
check(holderId(kim, nooMain.guid) == pixId and state(kim, nooMain.guid) == "guild" and kim.ns.People.Get(partId) == nil
    and hal.ns.GuildRecord.ClaimedByPlayers(GUILD2)[partId] == nil,
    "Move all: the guild links its other characters to the player's identity, and the guild identity goes")
logout(pix)

logout(hal)
logout(kim)
logout(lea)
logout(joe)

-- Enforced linking -------------------------------------------------------------------------------------

-- A guild enforcing linking: Mia an officer; Nia a member, with an alt in the guild she never linked; Oli, Nia's friend,
-- outside it.
local GUILD3 = 31000002
local miaAccount, niaAccount, oliAccount = account("Mia"), account("Nia"), account("Oli")
local miaMain = character("Mia Main", "Player-1-0000F601", MAGE, GUILD3)
local niaMain = character("Nia Main", "Player-1-0000F701", PRIEST, GUILD3)
local niaAlt = character("Nia Alt", "Player-1-0000F702", ROGUE, GUILD3)
local oliMain = character("Oli Main", "Player-1-0000F801", WARRIOR)
miaMain.rankIndex = 1
niaMain.friends, oliMain.friends = { oliMain }, { niaMain }
-- Nia's account knows its alt and its guild.
local niaFirstOnAlt = login(niaAccount, niaAlt)
run(5)
logout(niaFirstOnAlt)
local mia = login(miaAccount, miaMain)
slash(mia, "link")
local nia = login(niaAccount, niaMain)
slash(nia, "link")
local oli = login(oliAccount, oliMain)
slash(oli, "link")
run(60)
local niaId = nia.ns.Identity.Id()
check(state(mia, niaMain.guid) == "confirmed" and state(oli, niaMain.guid) == "confirmed", "Mia and Oli know Nia")
check(mia.ns.People.Find(niaAlt.guid) == nil, "not the alt she never linked")

local miaRevision = mia.ns.Identity.Revision()
clearLog()
mia.ns.Protocol.ChangeGuildSettings({ enable = true, enforceLinking = true })
run(60)
check(mia.ns.Identity.Revision() == miaRevision, "the rule turned on: no new revision for a member it changes nothing to")
check(nia.ns.Scopes.EnforcedLinkingChoiceNeeded() == GUILD3 and sent({ from = "Nia Main", distribution = "GUILD" }) == 0
    and mia.ns.People.Get(nia.ns.Identity.Id()).signedRecord.chars[niaAlt.guid] == nil,
    "a member with a character the rule adds must answer first: nothing goes to the guild until then")
local niaRevision = nia.ns.Identity.Revision()
clearLog()
nia.ns.Identity.SetEnforcedLinkingOptIn(GUILD3, true)
run(60)
check(nia.ns.Identity.Revision() > niaRevision and not nia.ns.Scopes.EnforcedLinkingChoiceNeeded(),
    "she opts in: a new revision")
check(sent({ from = "Nia Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1
    and sent({ from = "Nia Main", type = "ANNOUNCE", target = "Oli Main" }) == 0,
    "announced to the guild alone: what everyone else gets didn't change")
check(lastWantsAnnouncement({ from = "Nia Main", distribution = "GUILD" }) and sent({ type = "ANNOUNCE", target = "Nia Main" }) >= 1,
    "sharing with the guild just started: its members send theirs back")
local niaRecordForMia = mia.ns.People.Get(niaId).signedRecord
check(niaRecordForMia.chars[niaAlt.guid] and niaRecordForMia.guild.forced[niaAlt.guid],
    "a member of the guild gets the alt the rule adds, listed as forced")

clearLog()
levelUp(nia)
run(60)
check(sent({ from = "Nia Main", type = "REC", target = "Oli Main" }) == 1
    and oli.ns.People.Get(niaId).signedRecord.rev == nia.ns.Identity.Revision(),
    "her friend outside the guild asks for the new revision at her next announcement")
check(oli.ns.People.Get(niaId).signedRecord.chars[niaAlt.guid] == nil and oli.ns.People.Find(niaAlt.guid) == nil,
    "and gets her record without the alt: it never leaves the guild")

-- In one group with both: a change reaches them together, and each gets the record meant for them.
world.group = { niaMain, miaMain, oliMain }
nia.ns.settings.scopes.group = true
run(40)
clearLog()
nia.ns.Identity.SetNickname("Nini")
run(60)
check(sent({ from = "Nia Main", type = "ANNOUNCE", distribution = "PARTY" }) == 1
    and sent({ from = "Mia Main", type = "GET" }) == 1 and sent({ from = "Oli Main", type = "GET" }) == 1,
    "a change announced to a group holding a guild member and a friend: both ask")
check(mia.ns.People.Get(niaId).signedRecord.chars[niaAlt.guid] and not oli.ns.People.Get(niaId).signedRecord.chars[niaAlt.guid]
    and oli.ns.People.Get(niaId).signedRecord.rev == nia.ns.Identity.Revision(),
    "the guild member gets the alt, the friend the same revision without it")
world.group = {}
nia.ns.settings.scopes.group = false

-- Oli joins the guild: what he holds of Nia came from outside it, so he fetches it again and gets her alt.
oliMain.guild, oli.joinedGuild = GUILD3, true
fire(oli, "PLAYER_GUILD_UPDATE", "player")
run(120)
check(oli.ns.People.Get(niaId).signedRecord.chars[niaAlt.guid] and not oli.ns.People.Get(niaId).outdated,
    "a member joining the guild fetches again the records he held from outside it")
-- He leaves it: the alt its rule added is forgotten, not Nia.
oliMain.guild, oli.joinedGuild = nil, nil
fire(oli, "PLAYER_GUILD_UPDATE", "player")
run(5)
check(oli.ns.People.Find(niaAlt.guid) == nil and oli.ns.People.Get(niaId) ~= nil,
    "leaving the guild forgets the alt its rule added, not the person")

-- Nia plays her alt: the guild's rule makes it announce to the guild, and nowhere else.
logout(nia)
clearLog()
local niaOnAlt = login(niaAccount, niaAlt)
run(60)
check(sent({ from = "Nia Alt", type = "ANNOUNCE", distribution = "GUILD" }) == 1
    and sent({ from = "Nia Alt", type = "ANNOUNCE", distribution = "WHISPER" }) == 0,
    "a character the rule adds announces to its guild")
check(state(mia, niaAlt.guid) == "confirmed", "which confirms it")

-- Pia joins the guild while Nia plays her alt: the alt answers her GET with the guild's record.
local piaAccount = account("Pia")
local piaMain = character("Pia Main", "Player-1-0000F901", MAGE, GUILD3)
clearLog()
local pia = login(piaAccount, piaMain)
slash(pia, "link")
run(60)
check(sent({ from = "Nia Alt", type = "REC" }) >= 1 and sent({ from = "Pia Main", type = "GET", target = "Nia Alt" }) == 1,
    "a character the rule adds answers its guild's GETs")
check(pia.ns.People.Get(niaId).signedRecord.guild.forced[niaAlt.guid], "with the guild's record")
-- Qia never linked anything: her HELLO brings the members' back, so she learns the guild's rule and is
-- asked. Refusing sends nothing to the guild; opting in gives it an identity holding her character in it.
local qiaAccount = account("Qia")
local qiaMain = character("Qia Main", "Player-1-0000FA01", PRIEST, GUILD3)
clearLog()
local qia = login(qiaAccount, qiaMain)
run(60)
check(sent({ from = "Qia Main", text = HELLO, distribution = "GUILD" }) == 1
    and sent({ type = "ANNOUNCE", target = "Qia Main" }) >= 1 and sent({ type = "GET", target = "Qia Main" }) == 0,
    "a member with nothing to share announces empty: the members answer, and nobody asks for a record")
check(qia.ns.GuildSettings.EnforcesLinking(GUILD3) and qia.ns.Scopes.EnforcedLinkingChoiceNeeded() == GUILD3,
    "she learns the guild's rule from their answers, and must be asked")
qia.ns.Identity.SetEnforcedLinkingOptIn(GUILD3, false)
clearLog()
run(60)
check(not qia.ns.Scopes.EnforcedLinkingChoiceNeeded() and sent({ from = "Qia Main" }) == 0, "refusing: nothing to the guild")
qia.ns.Identity.SetEnforcedLinkingOptIn(GUILD3, true)
run(60)
check(state(mia, qiaMain.guid) == "confirmed" and holderId(mia, qiaMain.guid) == qia.ns.Identity.Id(),
    "opting in: the guild knows her character, under an identity without linked characters")
logout(qia)
-- Rob has an identity, from a character outside the guild, and doesn't know Mia: his unlinked character in the guild
-- still learns its rule, from settings whose signer he can't confirm, and is asked.
local robAccount = account("Rob")
local robMain = character("Rob Main", "Player-1-0000FB01", WARRIOR)
local robAlt = character("Rob Alt", "Player-1-0000FB02", MAGE, GUILD3)
local rob = login(robAccount, robMain)
slash(rob, "link")
run(5)
logout(rob)
rob = login(robAccount, robAlt)
run(60)
check(rob.ns.People.Get(mia.ns.Identity.Id()) == nil and rob.ns.GuildSettings.EnforcesLinking(GUILD3)
    and rob.ns.Scopes.EnforcedLinkingChoiceNeeded() == GUILD3,
    "a character that doesn't know the signer still learns the guild's rule, and must be asked")
-- Until he answers, that character is anonymous outside the guild too: in a group with Mia, it doesn't announce him.
world.group = { robAlt, miaMain }
rob.ns.settings.scopes.group = true
clearLog()
mia.ns.Protocol:SendCommMessage("WhosWho",
    mia.ns.Codec.Announcement(mia.ns.Identity.Id(), mia.ns.Identity.Revision(), 10, true, true, nil, nil, 0), "PARTY")
run(10)
check(sent({ from = "Rob Alt", type = "ANNOUNCE" }) == 0,
    "a character the guild's rule would add, not answered yet, never announces his identity")
world.group = {}
rob.ns.settings.scopes.group = false
-- He links that character: his identity is complete in the guild, so he accepted its rule. Unlinking it keeps that:
-- the guild still gets the character, which announces his identity to it, not NOID; turning the Guild scope off too.
local robKept = 0
rob.ns.Identity.OnGuildRuleKept(function(clubId) if clubId == GUILD3 then robKept = robKept + 1 end end)
rob.ns.Identity.Link(robAlt.guid)
run(30)
clearLog()
rob.ns.Identity.Unlink(robAlt.guid)
run(60)
check(rob.ns.Identity.EnforcedLinkingOptIn(GUILD3) == true and robKept == 1 and rob.ns.Scopes.EnforcedGuild() == GUILD3,
    "unlinking a character of a guild whose rule I accepted keeps the rule accepted, with a notice")
check(sent({ from = "Rob Alt", type = "ANNOUNCE", distribution = "GUILD" }) >= 1 and sent({ from = "Rob Alt", type = "NOID" }) == 0,
    "the character, unlinked, announces my identity to the guild, not NOID")
rob.ns.Scopes.Set("guild", false)
check(rob.ns.Scopes.SharesWithGuild() and robKept == 1, "the Guild scope off, the guild still gets my characters in it")
rob.ns.Scopes.Set("guild", true)
-- Mia, all her characters in the guild linked, accepted its rule without answering it: turning the Guild scope off
-- saves that answer, and the guild still gets her.
check(mia.ns.Identity.EnforcedLinkingOptIn(GUILD3) == nil and mia.ns.Scopes.GuildRuleAnswer() == "accepted",
    "all linked, the rule is accepted without an answer saved")
mia.ns.Scopes.Set("guild", false)
check(mia.ns.Identity.EnforcedLinkingOptIn(GUILD3) == true and mia.ns.Scopes.SharesWithGuild(),
    "turning the Guild scope off saves it as accepted: the guild still gets her characters in it")
mia.ns.Scopes.Set("guild", true)
logout(rob)
-- Sam refused the guild's rule on his alt in it; his main, linked, with the Guild scope on, joins it. The game gives the
-- roster before the club ID: until it does, the guild can't be told apart from one without the rule, so nothing goes.
local samAccount = account("Sam")
local samMain = character("Sam Main", "Player-1-0000FC01", WARRIOR)
local samAlt = character("Sam Alt", "Player-1-0000FC02", MAGE, GUILD3)
local sam = login(samAccount, samAlt)
run(60)
sam.ns.Identity.SetEnforcedLinkingOptIn(GUILD3, false)
logout(sam)
sam = login(samAccount, samMain)
slash(sam, "link")
run(30)
-- He knows Mia, a member of that guild, from a group.
world.group = { samMain, miaMain }
sam.ns.settings.scopes.group, mia.ns.settings.scopes.group = true, true
mia.ns.Protocol:SendCommMessage("WhosWho",
    mia.ns.Codec.Announcement(mia.ns.Identity.Id(), mia.ns.Identity.Revision(), 10, true, true, nil, nil, 0), "PARTY")
run(60)
check(state(sam, miaMain.guid) == "confirmed", "Sam knows Mia")
world.group = {}
sam.ns.settings.scopes.group, mia.ns.settings.scopes.group = false, false
clearLog()
fire(sam, "GUILD_INVITE_REQUEST", "Pia Main")
samMain.guild, sam.joinedGuild, sam.clubIdHidden = GUILD3, true, true
fire(sam, "PLAYER_GUILD_UPDATE", "player")
run(5)
check(sent({ from = "Sam Main", type = "ANNOUNCE" }) == 0, "joining, nothing goes to the guild before its club ID")
sam.clubIdHidden = nil
run(60)
check(sent({ from = "Sam Main", type = "HELLO" }) >= 1 and sent({ from = "Sam Main", type = "ANNOUNCE" }) == 0
    and sent({ from = "Sam Main", type = "REC" }) == 0,
    "then, the rule not accepted, only hellos: the guild never learns the identity")
local samTargets = {}
for _, entry in ipairs(world.log) do
    if entry.from == "Sam Main" and entry.distribution == "WHISPER" and entry.type == "HELLO" then
        samTargets[#samTargets + 1] = entry.target
    end
end
check(samTargets[1] == "Pia Main" and samTargets[2] == "Mia Main",
    "the members are whispered the inviter first, then by rank: the officer before the others")
check(sam.ns.Identity.EnforcedLinkingOptIn(GUILD3) == nil and sam.ns.Scopes.EnforcedLinkingChoiceNeeded() == GUILD3,
    "joining with another character, the refusal goes back to unanswered: he is asked again")
check(sent({ from = "Sam Main", type = "GET" }) == 0 and not sam.ns.Scopes.Allows("Mia Main"),
    "and nothing is asked of its members, even one known from elsewhere: the guild's rule decides for that guild")
logout(sam)

logout(niaOnAlt)
logout(mia)
logout(oli)
logout(pia)

-- A first list is never offered: Rex holds the settings, his list is still the one built when Oz enabled the lists.
do
    local GUILD4 = 31000004
    local ozMain = character("Oz Main", "Player-1-0000FD01", MAGE, GUILD4)
    local rexMain = character("Rex Main", "Player-1-0000FD02", WARRIOR, GUILD4)
    ozMain.rankIndex, rexMain.rankIndex = 1, 3
    local ozAccount, rexAccount = account("Oz"), account("Rex")
    local oz = login(ozAccount, ozMain)
    slash(oz, "link")
    local rex = login(rexAccount, rexMain)
    slash(rex, "link")
    run(60)
    oz.ns.Protocol.ChangeGuildSettings({ enable = true, enforceLinking = false })
    run(60)
    logout(oz)
    logout(rex)
    clearLog()
    rex = login(rexAccount, rexMain)
    run(10)
    local at = rex.ns.GuildList.Revision(GUILD4, rex.ns.Identity.Ruleset(rexMain.guid), 0)
    local announcement
    for _, entry in ipairs(world.log) do
        if entry.from == "Rex Main" and entry.type == "ANNOUNCE" then announcement = rex.ns.Codec.Decode(entry.text) end
    end
    check(rex.ns.GuildSettings.Get(GUILD4).enable and at == 0 and announcement and announcement.guildListAt == nil,
        "a member whose list is still a first one announces no list")
    local Crypto, hashes = rex.ns.Crypto, 0
    local sha512 = Crypto.SHA512
    Crypto.SHA512 = function(message)
        hashes = hashes + 1
        return sha512(message)
    end
    rex.ns.GuildList.Revision(GUILD4, rex.ns.Identity.Ruleset(rexMain.guid), 0)
    Crypto.SHA512 = sha512
    check(hashes == 0, "my list is hashed again only when its content changed")
    logout(rex)
end

-- A character the guild's rule adds, renamed: Lux opted in to the rule, her alt in the guild is unlinked.
do
    local GUILD6 = 31000006
    local kaiAccount, luxAccount = account("Kai"), account("Lux")
    local kaiMain = character("Kai Main", "Player-1-0000FD03", MAGE, GUILD6)
    local luxMain = character("Lux Main", "Player-1-0000FD04", PRIEST, GUILD6)
    local luxAlt = character("Lux Alt", "Player-1-0000FD05", ROGUE, GUILD6)
    kaiMain.rankIndex = 1
    local luxFirstOnAlt = login(luxAccount, luxAlt)
    run(5)
    logout(luxFirstOnAlt)
    local kai = login(kaiAccount, kaiMain)
    slash(kai, "link")
    local lux = login(luxAccount, luxMain)
    slash(lux, "link")
    run(60)
    kai.ns.Protocol.ChangeGuildSettings({ enable = true, enforceLinking = true })
    run(60)
    lux.ns.Identity.SetEnforcedLinkingOptIn(GUILD6, true)
    run(60)
    local luxId, luxRevision = lux.ns.Identity.Id(), lux.ns.Identity.Revision()
    logout(lux)
    world.characters["Lux Alt"] = nil
    luxAlt.name = "Lux Renamed"
    world.characters["Lux Renamed"] = luxAlt
    local luxOnAlt = login(luxAccount, luxAlt)
    run(120)
    check(luxOnAlt.ns.Identity.Revision() > luxRevision
        and kai.ns.People.Get(luxId).signedRecord.chars[luxAlt.guid].name == "Lux Renamed",
        "renamed, a character the rule adds starts a new revision: the guild gets its new name")
    logout(luxOnAlt)
    logout(kai)
end

-- Joining a guild before the game gives its club ID: Tom's alt is in Alpha, whose settings he holds; his main joins
-- Beta, whose officer Bea, with a modified client, signs settings for Alpha.
do
    local ALPHA, BETA = 31000007, 31000008
    local adaAccount, beaAccount, tomAccount = account("Ada"), account("Bea"), account("Tom")
    local adaMain = character("Ada Main", "Player-1-0000FE01", MAGE, ALPHA)
    local beaMain = character("Bea Main", "Player-1-0000FE02", PRIEST, BETA)
    local tomMain = character("Tom Main", "Player-1-0000FE03", WARRIOR)
    local tomAlt = character("Tom Alt", "Player-1-0000FE04", ROGUE, ALPHA)
    adaMain.rankIndex, beaMain.rankIndex = 1, 1
    local ada = login(adaAccount, adaMain)
    slash(ada, "link")
    local tom = login(tomAccount, tomAlt)
    slash(tom, "link")
    run(60)
    ada.ns.Protocol.ChangeGuildSettings({ enable = true, enforceLinking = false })
    run(60)
    local alphaRevision = tom.ns.GuildSettings.Revision(ALPHA)
    logout(tom)
    logout(ada)

    local bea = login(beaAccount, beaMain)
    slash(bea, "link")
    run(10)
    bea.ns.Protocol.ChangeGuildSettings({ enable = true, enforceLinking = false })
    run(10)
    tom = login(tomAccount, tomMain)
    slash(tom, "link")
    -- He knows Bea from a group.
    world.group = { tomMain, beaMain }
    tom.ns.settings.scopes.group, bea.ns.settings.scopes.group = true, true
    bea.ns.Protocol:SendCommMessage("WhosWho",
        bea.ns.Codec.Announcement(bea.ns.Identity.Id(), bea.ns.Identity.Revision(), 10, true, true, nil, nil, 0), "PARTY")
    run(60)
    world.group = {}
    tom.ns.settings.scopes.group, bea.ns.settings.scopes.group = false, false

    tomMain.guild, tom.joinedGuild, tom.clubIdHidden = BETA, true, true
    fire(tom, "PLAYER_GUILD_UPDATE", "player")
    run(5)
    local alphaSettings = bea.ns.GuildSettings.Change(ALPHA, { enable = false, enforceLinking = false }, beaMain.guid,
        SERVER_TIME_START + world.clock + 1000000)
    bea.ns.Protocol:SendCommMessage("WhosWho", bea.ns.Codec.GuildSettingsUpdate(alphaSettings), "WHISPER", "Tom Main")
    run(5)
    check(tom.ns.GuildSettings.Get(ALPHA).enable and tom.ns.GuildSettings.Revision(ALPHA) == alphaRevision,
        "before the club ID, settings naming another guild wait: those held of it stay")
    tom.clubIdHidden = nil
    run(60)
    check(tom.ns.GuildSettings.Get(ALPHA).enable and tom.ns.GuildSettings.Revision(ALPHA) == alphaRevision,
        "once the club ID is given, they are dropped: they are not about the guild joined")
    check(tom.ns.GuildSettings.Get(BETA).enable, "and the guild joined gets its own settings")
    logout(tom)
    logout(bea)
end

-- A refused record blocks only its sender: Vic, an officer, turns the guild's rule on while Ula is offline; Ned, below
-- the officers, with a modified client, sends her his own record at Vic's revision.
do
    local GUILD9 = 31000009
    local vicAccount, nedAccount, ulaAccount = account("Vic"), account("Ned"), account("Ula")
    local vicMain = character("Vic Main", "Player-1-0000FF01", MAGE, GUILD9)
    local nedMain = character("Ned Main", "Player-1-0000FF02", ROGUE, GUILD9)
    local ulaMain = character("Ula Main", "Player-1-0000FF03", PRIEST, GUILD9)
    vicMain.rankIndex, nedMain.rankIndex, ulaMain.rankIndex = 1, 3, 3
    local vic = login(vicAccount, vicMain)
    slash(vic, "link")
    local ned = login(nedAccount, nedMain)
    slash(ned, "link")
    local ula = login(ulaAccount, ulaMain)
    slash(ula, "link")
    run(60)
    vic.ns.Protocol.ChangeGuildSettings({ enable = true, enforceLinking = false })
    run(60)
    logout(ula)
    vic.ns.Protocol.ChangeGuildSettings({ enable = true, enforceLinking = true })
    run(60)
    local rev = vic.ns.GuildSettings.Revision(GUILD9)
    logout(vic)
    local nedSettings = ned.ns.GuildSettings.Change(GUILD9, { enable = true, enforceLinking = false }, nedMain.guid, rev)
    nedSettings.rev = rev
    nedSettings.sig = ned.ns.Identity.Sign(ned.ns.GuildSettings.Canonical(nedSettings))
    ula = login(ulaAccount, ulaMain)
    run(3)
    ned.ns.Protocol:SendCommMessage("WhosWho", ned.ns.Codec.GuildSettingsUpdate(nedSettings), "WHISPER", "Ula Main")
    run(60)
    check(not ula.ns.GuildSettings.EnforcesLinking(GUILD9), "a record signed below the officers is refused")
    clearLog()
    vic = login(vicAccount, vicMain)
    run(120)
    check(sent({ from = "Ula Main", type = "GSGET", target = "Vic Main" }) == 1 and ula.ns.GuildSettings.EnforcesLinking(GUILD9),
        "an officer announcing the same revision is still asked for it")
    logout(ula)
    logout(ned)
    logout(vic)
end

-- A list passing for another's: Ari, an officer, holds a list Dee doesn't (Cy arrived while Dee was offline); as Dee
-- logs in, Bo, with a modified client, sends a list of his own content under Ari's hash.
do
    local GUILD10 = 31000010
    local ariAccount, boAccount, cyAccount, deeAccount = account("Ari"), account("Bo"), account("Cy"), account("Dee")
    local ariMain = character("Ari Main", "Player-1-0000EE01", MAGE, GUILD10)
    local boMain = character("Bo Main", "Player-1-0000EE02", ROGUE, GUILD10)
    local cyMain = character("Cy Main", "Player-1-0000EE03", PRIEST, GUILD10)
    local deeMain = character("Dee Main", "Player-1-0000EE04", WARRIOR, GUILD10)
    ariMain.rankIndex, boMain.rankIndex, cyMain.rankIndex, deeMain.rankIndex = 1, 3, 3, 3
    local ari = login(ariAccount, ariMain)
    slash(ari, "link")
    local bo = login(boAccount, boMain)
    slash(bo, "link")
    local dee = login(deeAccount, deeMain)
    slash(dee, "link")
    run(60)
    ari.ns.Protocol.ChangeGuildSettings({ enable = true, enforceLinking = false })
    run(120)
    logout(dee)
    local cy = login(cyAccount, cyMain)
    slash(cy, "link")
    run(120)
    logout(cy)
    local at, hash = ari.ns.GuildList.Revision(GUILD10, ari.ns.Identity.Ruleset(ariMain.guid), SERVER_TIME_START + world.clock)
    local entries = {}
    for i = 1, 300 do entries[("%064x"):format(i)] = 1 end
    clearLog()
    dee = login(deeAccount, deeMain)
    run(2)
    local inbox = inboxFrame(dee)
    local onUpdate, frames, hashFrames = inbox.scripts.OnUpdate, 0, 0
    inbox.scripts.OnUpdate = function(...)
        frames = frames + 1
        return onUpdate(...)
    end
    local hashList = dee.ns.GuildList.Hash
    dee.ns.GuildList.Hash = function(...)
        local from = frames
        local result = hashList(...)
        hashFrames = math.max(hashFrames, frames - from)
        return result
    end
    bo.ns.Protocol:SendCommMessage("WhosWho", bo.ns.Codec.GuildListUpdate(GUILD10, at, hash, entries, {}), "GUILD")
    run(120)
    inbox.scripts.OnUpdate, dee.ns.GuildList.Hash = onUpdate, hashList
    check(sent({ from = "Dee Main", type = "GLGET", target = "Ari Main" }) == 1 and dee.ns.People.Find(cyMain.guid) ~= nil,
        "a list whose hash isn't that of its content is dropped: the officer's list is still asked for")
    -- 300 identities: about 20 KB to hash, 160 SHA-512 blocks.
    check(hashFrames > 30, ("a received list's hash is spread over frames (%d)"):format(hashFrames))
    logout(dee)
    logout(bo)
    logout(ari)
end

-- Message formats -------------------------------------------------------------------------------------

do
    local Codec, id = ann.ns.Codec, ann.ns.Identity.Id()
    local decoded = Codec.Decode(Codec.Announcement(id, 3, 20, true, false, nil, nil, 1791403200))
    check(decoded and decoded.type == "ANNOUNCE" and decoded.rev == 3 and decoded.acceptsGet and not decoded.wantsAnnouncement
        and decoded.guildListAt == nil and decoded.guildSettingsRev == 1791403200, "an announcement decodes, without a guild list")
    decoded = Codec.Decode(Codec.Announcement(id, 3, 20, true, false, 1791403300, "9f2c41ab", 0))
    check(decoded and decoded.guildListAt == 1791403300 and decoded.guildListHash == "9f2c41ab", "with a guild list, its revision")
    check(Codec.Decode("2 ANNOUNCE " .. id .. " 3 20 1 0 0 0 later fields") ~= nil, "fields a later version adds are ignored")
    check(Codec.Decode("2 ANNOUNCE " .. id .. " 3 20 1 0 0") == nil, "an announcement without the guild settings field is refused")
    check(Codec.Decode("2 ANNOUNCE " .. id .. " 3 20 1 0 x 0") == nil, "a malformed guild list revision is refused")
    check(Codec.Decode("1 ANNOUNCE " .. id .. " 3 20 1 0 0 0") == nil and Codec.Header("1 GET " .. id) == nil,
        "the betas' protocol version 1 is ignored")

    decoded = Codec.Decode(Codec.Hello("1.0.3"))
    check(decoded and decoded.type == "HELLO" and decoded.version == "1.0.3", "a HELLO carries the add-on version")
    decoded = Codec.Decode(Codec.Hello("-"))
    check(decoded and decoded.type == "HELLO" and decoded.version == nil, "a copy without one sends -, read as none")
    check(Codec.Decode(Codec.Hello("1.0.4-beta.2")).version == "1.0.4-beta.2" and Codec.Decode("2 HELLO 1.0.3 later").version == "1.0.3",
        "a pre-release keeps its suffix; fields a later version adds are ignored")

    local other = ("%064x"):format(7)
    check(#Codec.Decode(Codec.RecordRequest({ id, id, id })).ids == 3
        and #Codec.Decode(Codec.RecordRequest({ id, id, id }) .. " " .. other).ids == 3,
        "a GET names one to three identities: a fourth is not read")
    decoded = Codec.Decode("2 GET G1234 " .. id .. " later")
    check(decoded and #decoded.ids == 1 and decoded.ids[1] == id and Codec.Decode("2 GET G1234") == nil,
        "tokens that aren't identity IDs are skipped; without any ID, nothing is asked")

    local signedRecord = ann.ns.Identity.SignedRecord(true)
    local text = Codec.RecordUpdate(signedRecord)
    local before = unpackedCount
    local messageType, header = Codec.Header(text)
    check(messageType == "REC" and header.id == id and header.rev == signedRecord.rev and unpackedCount == before,
        "a REC's header gives whose record and which revision, read without unpacking")
    check(Codec.Decode(text).signedRecord.id == id, "its payload follows the header")
    check(Codec.Header(text:gsub("^2 REC (%x+) (%d+) : ", "2 REC %1 %2 later : ")) == "REC"
        and Codec.Decode((text:gsub("^2 REC (%x+) (%d+) : ", "2 REC %1 %2 later : "))) ~= nil,
        "header fields a later version adds before the separator are ignored")
    check(Codec.Decode((text:gsub("^2 REC (%x+) (%d+) : ", "2 REC %1 " .. signedRecord.rev + 1 .. " : "))) == nil,
        "a payload that doesn't match its header is dropped")
    check(Codec.Header((text:gsub(" : ", " "))) == nil, "a payload without its separator is refused")
    messageType, header = Codec.Header(Codec.GuildListUpdate(7, 100, "9f2c41ab", { [id] = 3 }, {}))
    check(messageType == "GLIST" and header.guild == 7 and header.at == 100 and header.hash == "9f2c41ab",
        "a GLIST's header gives its guild and revision")
end

-- Guild record messages ---------------------------------------------------------------------------------

do
    local Codec, id, guildId = ann.ns.Codec, ann.ns.Identity.Id(), "G000000000000f601"
    local request = Codec.Decode(Codec.GuildRecordRequest({ id, guildId }))
    check(request and request.type == "GIGET" and request.ids[1] == id and request.ids[2] == guildId,
        "a GIGET names player and guild identity IDs")
    check(Codec.Decode("2 GIGET G123") == nil, "and nothing else")
    local list = Codec.Decode(Codec.GuildListUpdate(7, 100, "9f2c41ab", { [id] = 3 }, { [guildId] = 5, [id] = 4 }))
    check(list and list.entries[id] == 3 and list.guildEntries[guildId] == 5 and list.guildEntries[id] == 4,
        "a GLIST carries the guild's records apart from the identities, the same ID in both")
    local entries, guildEntries = {}, {}
    for i = 1, 1500 do entries[("%064x"):format(i)] = 1 end
    for i = 1, 501 do guildEntries[("G%016x"):format(i)] = 1 end
    check(Codec.Decode(Codec.GuildListUpdate(7, 100, "9f2c41ab", entries, guildEntries)) == nil,
        "a GLIST holds at most 2 000 identities and guild records together")

    -- Every message with a binary payload is logged with its version and type only.
    local Diagnostic = ann.ns.Diagnostic
    ann.ns.settings.diagnostic.enable = true
    local payloadMessages = {
        Codec.RecordUpdate({ id = ("%064x"):format(1), rev = 1 }), Codec.GuildSettingsUpdate({ guild = 7, rev = 1 }),
        Codec.GuildListUpdate(7, 100, "9f2c41ab", {}, {}), Codec.GuildRecordUpdate({ guild = 7, id = "G000000000000f601", rev = 1 }),
    }
    for _, text in ipairs(payloadMessages) do Diagnostic.MessageReceived(text, "GUILD", "Bob Main") end
    local shortened = true
    for i = 1, #payloadMessages do
        local entry = Diagnostic.Messages()[i]
        shortened = shortened and entry.text:match("^2 %u+ [%w ]+$") ~= nil and entry.size > #entry.text
    end
    ann.ns.settings.diagnostic.enable = false
    check(shortened, "the diagnostic log keeps the header of a REC, GSET, GLIST and GIREC, and leaves out the payload")
end

-- Hello -----------------------------------------------------------------------------------------------

do
    local GUILD13 = 31000013
    local ikeMain = character("Ike Main", "Player-1-0000FB01", MAGE, GUILD13)
    local jaxMain = character("Jax Main", "Player-1-0000FB02", ROGUE, GUILD13)
    local kipMain = character("Kip Main", "Player-1-0000FB03", PRIEST, GUILD13)
    ikeMain.addonVersion, jaxMain.addonVersion, kipMain.addonVersion = "1.0.3", "1.0.1", "1.2.0"
    local ikeAccount, jaxAccount = account("Ike"), account("Jax")
    local ike = login(ikeAccount, ikeMain)
    slash(ike, "link")
    run(60)
    logout(ike)
    local jax = login(jaxAccount, jaxMain)
    slash(jax, "link")
    run(60)
    clearLog()
    ike = login(ikeAccount, ikeMain)
    run(60)
    local first = nil
    for _, entry in ipairs(world.log) do
        if entry.from == "Ike Main" and entry.distribution == "GUILD" and not first then first = entry.text end
    end
    check(first == "2 HELLO 1.0.3" and sent({ from = "Ike Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1,
        "my first message on a channel in a session is my HELLO, with my version, then my announcement")
    check(sent({ from = "Jax Main", type = "HELLO" }) == 0 and sent({ from = "Jax Main", type = "ANNOUNCE", target = "Ike Main" }) == 1,
        "an answer goes without a HELLO, and a HELLO with my announcement gets one answer")
    clearLog()
    levelUp(ike)
    run(1)
    check(sent({ from = "Ike Main", type = "HELLO" }) == 0 and sent({ from = "Ike Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1,
        "my later announcements there go without it")
    check(ike.ns.Protocol.NewestVersion() == nil, "a newer client learns nothing from an older one's answers")
    check(jax.ns.Protocol.NewestVersion() == "1.0.3", "the older one learns the newer version from its HELLO")

    clearLog()
    local kip = login(account("Kip"), kipMain)
    run(10)
    check(sent({ from = "Ike Main", type = "HELLO", target = "Kip Main" }) == 0
        and sent({ from = "Kip Main", type = "HELLO", distribution = "GUILD" }) == 1,
        "a HELLO from a newer version gets no HELLO back")
    clearLog()
    logout(jax)
    jax = login(jaxAccount, jaxMain)
    local notices = {}
    jax.env.print = function(line) if line:find("newer version", 1, true) then notices[#notices + 1] = line end end
    run(10)
    check(#notices == 1, "a release newer than mine is told once a session, however many players have it")
    check(sent({ from = "Ike Main", type = "HELLO", target = "Jax Main" }) == 1
        and sent({ from = "Kip Main", type = "HELLO", target = "Jax Main" }) == 1
        and jax.ns.Protocol.NewestVersion() == "1.2.0",
        "an older one gets the newer ones' HELLO back, and learns the newest")

    -- A pre-release before its release, a build after the tag after it, each by its number.
    local inOrder = true
    for _, version in ipairs({ "1.3.4-alpha.2", "1.3.4-beta.1", "1.3.4-beta.2", "1.3.4-rc.1", "1.3.4", "1.3.4-2-g1a2b3c4",
        "1.3.4-10-g1a2b3c4", "1.3.10" }) do
        jax.comm("WhosWho", ike.ns.Codec.Hello(version), "GUILD", "Vee Main")
        run(1)
        inOrder = inOrder and jax.ns.Protocol.NewestVersion() == version
    end
    check(inOrder, "versions compare as numbers, a pre-release before its release, a build after the tag after it")
    jax.comm("WhosWho", ike.ns.Codec.Hello("1.3.10-custom"), "GUILD", "Vee Main")
    jax.comm("WhosWho", ike.ns.Codec.Hello("1.2.9"), "GUILD", "Vee Main")
    run(1)
    check(jax.ns.Protocol.NewestVersion() == "1.3.10", "another suffix counts as the release, an older version as older")
    clearLog()
    ike.comm("WhosWho", ike.ns.Codec.Hello("1.0.3-beta.1"), "GUILD", "Vee Main")
    run(1)
    check(sent({ from = "Ike Main", type = "HELLO", target = "Vee Main" }) == 1, "a pre-release of my version is older")

    -- A player on a release isn't told about a pre-release; one on a pre-release is told about any newer version.
    logout(kip)
    local kipNotices = {}
    kip = login(account("Kip"), kipMain)
    kip.env.print = function(line) if line:find("newer version", 1, true) then kipNotices[#kipNotices + 1] = line end end
    run(10)
    kip.comm("WhosWho", ike.ns.Codec.Hello("1.3.0-beta.1"), "GUILD", "Vee Main")
    run(1)
    check(#kipNotices == 0, "a release player isn't told about a pre-release")
    kip.comm("WhosWho", ike.ns.Codec.Hello("1.3.0"), "GUILD", "Vee Main")
    run(1)
    check(#kipNotices == 1, "but about the release that follows it")
    logout(kip)
    kipMain.addonVersion = "1.3.0-beta.1"
    kipNotices = {}
    kip = login(account("Kip"), kipMain)
    kip.env.print = function(line) if line:find("newer version", 1, true) then kipNotices[#kipNotices + 1] = line end end
    kip.ns.settings.versionNotice.enable = false
    run(10)
    kip.comm("WhosWho", ike.ns.Codec.Hello("1.3.0-beta.2"), "GUILD", "Vee Main")
    run(1)
    check(#kipNotices == 0, "with the notice turned off, nothing is printed")
    logout(kip)
    kipNotices = {}
    kip = login(account("Kip"), kipMain)
    kip.env.print = function(line) if line:find("newer version", 1, true) then kipNotices[#kipNotices + 1] = line end end
    kip.ns.settings.versionNotice.enable = true
    run(10)
    kip.comm("WhosWho", ike.ns.Codec.Hello("1.3.0-beta.2"), "GUILD", "Vee Main")
    run(1)
    check(#kipNotices == 1, "a pre-release player is told about a newer pre-release")
    kipMain.addonVersion = "1.2.0"

    -- My HELLO back greets that player: my announcements to them later go without another.
    local louMain = character("Lou Main", "Player-1-0000FB04", WARRIOR)
    louMain.addonVersion = "0.9.0"
    local lou = login(account("Lou"), louMain)
    slash(lou, "link")
    lou.ns.settings.scopes.whispers, ike.ns.settings.scopes.whispers = true, true
    run(60)
    clearLog()
    whisper(lou, ikeMain)
    run(10)
    whisper(ike, louMain)
    run(10)
    check(sent({ from = "Lou Main", type = "HELLO", target = "Ike Main" }) == 1
        and sent({ from = "Ike Main", type = "HELLO", target = "Lou Main" }) == 1
        and sent({ from = "Ike Main", type = "ANNOUNCE", target = "Lou Main" }) >= 1,
        "a HELLO back greets that player: my announcement to them later goes without another")
    logout(lou)
    logout(kip)
    logout(jax)
    logout(ike)
end

-- Unwanted payloads ---------------------------------------------------------------------------------------

do
    local Codec, record = bob.ns.Codec, ann.ns.Identity.SignedRecord(true)
    local before = unpackedCount
    bob.comm("WhosWho", Codec.RecordUpdate(record), "GUILD", "Ann Main")
    run(1)
    check(bob.ns.People.Get(record.id).signedRecord.rev == record.rev and unpackedCount == before + 1,
        "a REC of the revision I hold is still unpacked: a copy from my guild may replace it")
    local older = {}
    for key, value in pairs(record) do older[key] = value end
    older.rev = record.rev - 1
    before = unpackedCount
    bob.comm("WhosWho", Codec.RecordUpdate(older), "GUILD", "Ann Main")
    run(1)
    check(unpackedCount == before, "an older one isn't unpacked")
end

-- A more recent list lacking the guild's records: the officer who takes it announces its own back.
do
    local GUILD12 = 31000012
    local zedAccount, yulAccount = account("Zed"), account("Yul")
    local zedMain = character("Zed Main", "Player-1-0000F901", MAGE, GUILD12)
    local yulMain = character("Yul Main", "Player-1-0000F902", ROGUE, GUILD12)
    local quinMain = character("Quin Main", "Player-1-0000F903", WARRIOR, GUILD12)
    zedMain.rankIndex, yulMain.rankIndex, quinMain.rankIndex = 1, 3, 3
    local zed = login(zedAccount, zedMain)
    slash(zed, "link")
    local yul = login(yulAccount, yulMain)
    slash(yul, "link")
    run(60)
    zed.ns.Protocol.ChangeGuildSettings({ enable = true, enforceLinking = false })
    run(60)
    logout(yul)
    local QUIN = "G000000000000f903"
    local zedRuleset = zed.ns.Identity.Ruleset(zedMain.guid)
    zed.ns.Protocol.SendGuildRecord(zed.ns.GuildRecord.Link(GUILD12, QUIN, quinMain.guid,
        { name = quinMain.name, ruleset = zedRuleset, classID = quinMain.classID }))
    run(60)
    logout(zed)
    yul = login(yulAccount, yulMain)
    run(60)
    -- A second more recent than the officer's list at its login, older than the officer's renewal that follows.
    yul.ns.GuildList.Renew(GUILD12, yul.ns.Identity.Ruleset(yulMain.guid), SERVER_TIME_START + world.clock + 1)
    clearLog()
    zed = login(zedAccount, zedMain)
    for _ = 1, 30 do
        if sent({ from = "Yul Main", type = "GLIST" }) > 0 then break end
        run(1)
    end
    -- Once given, Yul's own list changes and is dated after the officer's renewal to come, as when the member gains
    -- identities from the answers to its login.
    yul.ns.GuildList.Renew(GUILD12, yul.ns.Identity.Ruleset(yulMain.guid), SERVER_TIME_START + world.clock + 3600)
    run(60)
    check(sent({ from = "Zed Main", type = "GLGET", target = "Yul Main" }) == 1
        and sent({ from = "Yul Main", type = "GLGET", target = "Zed Main" }) == 1
        and yul.ns.GuildRecord.Held(GUILD12, QUIN) ~= nil,
        "an officer taking a more recent list that lacks the guild's records announces its own, and the member who gave it takes it, though its own list changed since")
    check(sent({ from = "Zed Main", type = "ANNOUNCE", distribution = "GUILD" }) == 2
        and sent({ from = "Yul Main", type = "ANNOUNCE", distribution = "GUILD" }) == 0,
        "once: the member's list then lacks nothing the officer holds")
    logout(zed)
    logout(yul)
end

-- The message queue -------------------------------------------------------------------------------------

do
    local GUILD11 = 31000011
    local umaAccount, wesAccount = account("Uma"), account("Wes")
    local umaMain = character("Uma Main", "Player-1-0000EF01", MAGE, GUILD11)
    local wesMain = character("Wes Main", "Player-1-0000EF02", WARRIOR, GUILD11)
    local uma = login(umaAccount, umaMain)
    slash(uma, "link")
    run(60)
    local umaId, umaRecord = uma.ns.Identity.Id(), uma.ns.Identity.SignedRecord(true)
    logout(uma)
    local wes = login(wesAccount, wesMain)
    slash(wes, "link")
    run(60)

    wesMain.inCombat = true
    clearLog()
    uma = login(umaAccount, umaMain)
    run(10)
    check(sent({ from = "Wes Main", type = "GET" }) == 0 and wes.ns.People.Get(umaId) == nil,
        "a message received in combat waits")
    wesMain.inCombat = false
    fire(wes, "PLAYER_REGEN_ENABLED")
    run(10)
    check(sent({ from = "Wes Main", type = "GET", target = "Uma Main" }) == 1 and wes.ns.People.Get(umaId) ~= nil,
        "and is handled once combat ends")

    -- One payload in a frame; the messages after it wait their turn.
    local decoded = {}
    local decode = wes.ns.Codec.Decode
    wes.ns.Codec.Decode = function(text)
        decoded[#decoded + 1] = (wes.ns.Codec.Header(text))
        return decode(text)
    end
    local text = uma.ns.Codec.RecordUpdate(umaRecord)
    wes.comm("WhosWho", text, "GUILD", "Uma Main")
    wes.comm("WhosWho", text, "GUILD", "Uma Main")
    wes.comm("WhosWho", HELLO, "GUILD", "Uma Main")
    local inbox = inboxFrame(wes)
    local byFrame = {}
    for i = 1, 3 do
        inbox.scripts.OnUpdate(inbox, 0.016)
        byFrame[i] = table.concat(decoded, " ")
    end
    wes.ns.Codec.Decode = decode
    check(byFrame[1] == "REC" and byFrame[2] == "REC REC" and byFrame[3] == "REC REC HELLO",
        ("one payload in a frame, in arrival order (%s / %s / %s)"):format(byFrame[1], byFrame[2], byFrame[3]))
    run(10)

    -- A verification started before combat waits for its end.
    uma.ns.Identity.SetNickname("Umi")
    wes.comm("WhosWho", uma.ns.Codec.RecordUpdate(uma.ns.Identity.SignedRecord(true)), "GUILD", "Uma Main")
    inbox.scripts.OnUpdate(inbox, 0.016)
    wesMain.inCombat = true
    run(10)
    check(wes.ns.People.Nickname(umaId) == "Uma Main", "a record whose signature I check in combat waits")
    wesMain.inCombat = false
    fire(wes, "PLAYER_REGEN_ENABLED")
    run(10)
    check(wes.ns.People.Nickname(umaId) == "Umi", "and is accepted once combat ends")

    -- What a gathering sends waits for the end of combat.
    clearLog()
    wes.ns.Identity.SetNickname("Wesley")
    wesMain.inCombat = true
    run(60)
    check(sent({ from = "Wes Main", type = "ANNOUNCE" }) == 0, "my change of revision isn't announced in combat")
    wesMain.inCombat = false
    run(10)
    check(sent({ from = "Wes Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1, "it is once combat ends")
    logout(uma)
    logout(wes)
end

-- A guild nickname -----------------------------------------------------------------------------------------

-- Abe sets a nickname in his guild, which doesn't enforce linking: Bia, in it, gets it; Cal, his friend outside it,
-- doesn't.
do
    local GUILD14 = 31000014
    local abeMain = character("Abe Main", "Player-1-00010001", MAGE, GUILD14)
    local biaMain = character("Bia Main", "Player-1-00010101", PRIEST, GUILD14)
    local calMain = character("Cal Main", "Player-1-00010201", WARRIOR)
    abeMain.friends, calMain.friends = { calMain }, { abeMain }
    local abe = login(account("Abe"), abeMain)
    slash(abe, "link")
    abe.ns.Identity.SetNickname("Abraham")
    local bia = login(account("Bia"), biaMain)
    slash(bia, "link")
    local cal = login(account("Cal"), calMain)
    slash(cal, "link")
    run(60)
    local abeId = abe.ns.Identity.Id()
    check(bia.ns.People.Nickname(abeId) == "Abraham" and cal.ns.People.Nickname(abeId) == "Abraham",
        "without a guild nickname, everyone gets the same one")

    clearLog()
    abe.ns.Identity.SetGuildNickname(GUILD14, "Abe")
    run(60)
    check(sent({ from = "Abe Main", type = "ANNOUNCE", distribution = "GUILD" }) == 1
        and sent({ from = "Abe Main", type = "ANNOUNCE", target = "Cal Main" }) == 0,
        "a guild nickname set: announced to the guild alone, what everyone else gets didn't change")
    check(bia.ns.People.Nickname(abeId) == "Abe" and bia.ns.People.Get(abeId).signedRecord.guild.nickname == "Abe",
        "a guild member shows it")

    clearLog()
    levelUp(abe)
    run(60)
    check(sent({ from = "Abe Main", type = "REC", target = "Cal Main" }) == 1
        and cal.ns.People.Get(abeId).signedRecord.rev == abe.ns.Identity.Revision()
        and cal.ns.People.Get(abeId).signedRecord.guild.id == nil and cal.ns.People.Nickname(abeId) == "Abraham",
        "his friend outside the guild gets the same revision without the guild's entry")
    logout(abe)
    logout(bia)
    logout(cal)
end

-- Contents per recipient ----------------------------------------------------------------------------------

-- Eli, Guild scope off, opted in to his guild's rule: Fox, a member and his friend, gets his linked characters and the
-- guild's entry; Gil, a member only, the guild's entry alone; Hob, his friend outside the guild, no guild entry. In one
-- group with all three, with his Group scope on, both members also get his linked characters, and Hob still nothing of
-- the guild.
do
    local GUILD15 = 31000015
    local daxMain = character("Dax Main", "Player-1-00020001", MAGE, GUILD15)
    local eliMain = character("Eli Main", "Player-1-00020101", PRIEST, GUILD15)
    local eliAlt = character("Eli Alt", "Player-1-00020102", ROGUE, GUILD15)
    local foxMain = character("Fox Main", "Player-1-00020201", WARRIOR, GUILD15)
    local gilMain = character("Gil Main", "Player-1-00020301", MAGE, GUILD15)
    local hobMain = character("Hob Main", "Player-1-00020401", WARRIOR)
    -- A second member who is his friend: two players asking for the same content, one GUILD message would be cheaper.
    local katMain = character("Kat Main", "Player-1-00020501", PRIEST, GUILD15)
    daxMain.rankIndex = 1
    eliMain.friends, foxMain.friends, hobMain.friends = { foxMain, hobMain, katMain }, { eliMain }, { eliMain }
    katMain.friends = { eliMain }
    local eliAccount = account("Eli")
    -- Eli's account knows its alt and its guild.
    local eliFirstOnAlt = login(eliAccount, eliAlt)
    run(5)
    logout(eliFirstOnAlt)
    local dax = login(account("Dax"), daxMain)
    slash(dax, "link")
    local eli = login(eliAccount, eliMain)
    eli.ns.settings.scopes.guild = false
    slash(eli, "link")
    eli.ns.Identity.SetNickname("Elo")
    local fox = login(account("Fox"), foxMain)
    slash(fox, "link")
    local gil = login(account("Gil"), gilMain)
    slash(gil, "link")
    local hob = login(account("Hob"), hobMain)
    slash(hob, "link")
    local kat = login(account("Kat"), katMain)
    slash(kat, "link")
    run(60)
    dax.ns.Protocol.ChangeGuildSettings({ enable = true, enforceLinking = true })
    run(60)
    eli.ns.Identity.SetEnforcedLinkingOptIn(GUILD15, true)
    run(120)
    local eliId = eli.ns.Identity.Id()
    local function held(session) return session.ns.People.Get(eliId) and session.ns.People.Get(eliId).signedRecord end

    local forFox, forGil, forHob = held(fox), held(gil), held(hob)
    check(forFox and forFox.main == eliMain.guid and forFox.guild.id == GUILD15 and forFox.guild.forced[eliAlt.guid]
        and fox.ns.People.Nickname(eliId) == "Elo",
        "a member who is my friend gets my linked characters and the guild's entry")
    check(held(kat).main ~= nil and held(kat).guild.id == GUILD15, "and so does the second one")
    check(forGil and forGil.main == nil and forGil.nickname == nil and forGil.guild.id == GUILD15
        and forGil.guild.main == eliMain.guid and gil.ns.People.Nickname(eliId) == "Eli Main",
        "a member only gets the guild's entry alone: no nickname, shown under the guild main")
    check(forHob and forHob.guild.id == nil and not forHob.chars[eliAlt.guid] and hob.ns.People.Nickname(eliId) == "Elo",
        "a friend outside the guild gets no guild entry")

    world.group = { eliMain, foxMain, gilMain, hobMain }
    eli.ns.settings.scopes.group = true
    run(40)
    clearLog()
    eli.ns.Identity.SetNickname("Eliot")
    run(60)
    forFox, forGil, forHob = held(fox), held(gil), held(hob)
    local revision = eli.ns.Identity.Revision()
    check(forHob.rev == revision and forHob.guild.id == nil and not forHob.chars[eliAlt.guid]
        and sent({ from = "Eli Main", type = "REC", distribution = "PARTY" }) == 0,
        "in one group, the friend outside the guild still gets no guild entry: no record on the group channel")
    check(forFox.rev == revision and forFox.main ~= nil and forFox.guild.id == GUILD15
        and forGil.rev == revision and forGil.main ~= nil and forGil.guild.id == GUILD15,
        "and each member gets the general part too, which the Group scope allows, with the guild's entry")
    world.group = {}
    for _, session in ipairs({ dax, eli, fox, gil, hob, kat }) do logout(session) end
end

-- Guild invite request --------------------------------------------------------------------------------------

-- Lux's main is in Mox's guild; Lux plays an alt outside it, which Mox never met, Whispers scope off on both sides.
-- "ginv" to Mox, an officer: Lux announces, Mox answers and fetches the record, the alt is confirmed, and Mox is asked.
do
    local GUILD16 = 31000016
    local moxMain = character("Mox Main", "Player-1-00030001", MAGE, GUILD16)
    local nedMain = character("Ned Main", "Player-1-00030101", PRIEST, GUILD16)
    local nedAlt = character("Ned Alt", "Player-1-00030102", ROGUE)
    moxMain.rankIndex = 1
    local nedAccount = account("Ned")
    local mox = login(account("Mox"), moxMain)
    slash(mox, "link")
    local nedOnMain = login(nedAccount, nedMain)
    slash(nedOnMain, "link")
    run(60)
    local nedId = nedOnMain.ns.Identity.Id()
    check(select(2, nedOnMain.ns.People.Find(moxMain.guid)).rankIndex == 1,
        "a guild member's rank is kept, from my roster: the officers to ask for an invite")
    logout(nedOnMain)
    local nedOnAlt = login(nedAccount, nedAlt)
    slash(nedOnAlt, "link")
    nedOnAlt.ns.settings.scopes.whispers = false
    mox.ns.settings.scopes.whispers = false
    run(60)
    check(mox.ns.People.Find(nedAlt.guid) == nil, "the officer doesn't know the alt")

    clearLog()
    whisper(nedOnAlt, moxMain, "hi")
    run(30)
    check(sent({ from = "Ned Alt", type = "ANNOUNCE" }) == 0, "a plain whisper sends no announcement, Whispers scope off")

    clearLog()
    whisper(nedOnAlt, moxMain, "ginv")
    run(30)
    check(sent({ from = "Ned Alt", type = "ANNOUNCE", target = "Mox Main" }) == 1
        and sent({ from = "Mox Main", target = "Ned Alt" }) == 0 and mox.ns.People.Find(nedAlt.guid) == nil,
        "a guild that doesn't accept invite requests: the officer ignores it")

    mox.ns.Protocol.ChangeGuildSettings({ enable = true, enforceLinking = false, inviteRequests = true })
    run(60)
    clearLog()
    whisper(nedOnAlt, moxMain, " GINV ")
    run(30)
    check(sent({ from = "Ned Alt", type = "ANNOUNCE", target = "Mox Main" }) == 1,
        "once the guild accepts them, a request announces to the officer again, whatever the Whispers scope")
    check(sent({ from = "Mox Main", type = "GET", target = "Ned Alt" }) == 1
        and sent({ from = "Mox Main", type = "ANNOUNCE", target = "Ned Alt" }) == 1,
        "the officer answers with an announcement, and asks for the record that lists the alt")
    check(state(mox, nedAlt.guid) == "confirmed" and holderId(mox, nedAlt.guid) == nedId
        and mox.ns.Scopes.GuildInviteRequests()["Ned Alt"] == nedAlt.guid,
        "the alt is confirmed under the identity whose main is in the guild: the officer can be asked")
    run(90)
    check(next(mox.ns.Scopes.GuildInviteRequests()) == nil, "the request lasts a minute")

    -- From the button: GINV to each of the officer's characters, the one offline lost, then the announcement. The
    -- officer meets a character it never saw, which nothing else shows it: the GUID GINV gives confirms it.
    logout(nedOnAlt)
    local nedThird = character("Ned Third", "Player-1-00030103", WARRIOR)
    local nedOnThird = login(nedAccount, nedThird)
    slash(nedOnThird, "link")
    nedOnThird.ns.settings.scopes.whispers = false
    run(60)
    check(mox.ns.People.Find(nedThird.guid) == nil, "the officer doesn't know this one either")
    clearLog()
    nedOnThird.ns.Protocol.AskGuildInvite({ "Mox Main", "Mox Elsewhere" })
    run(30)
    check(sent({ from = "Ned Third", type = "GINV", target = "Mox Main" }) == 1
        and sent({ from = "Ned Third", type = "GINV", target = "Mox Elsewhere" }) == 1
        and sent({ from = "Ned Third", type = "ANNOUNCE", target = "Mox Main" }) == 1,
        "the request goes to each of the officer's characters, with the announcement")
    check(state(mox, nedThird.guid) == "confirmed" and holderId(mox, nedThird.guid) == nedId
        and mox.ns.Scopes.GuildInviteRequests()["Ned Third"] == nedThird.guid,
        "the officer confirms the character by the GUID it gave, and can be asked")
    logout(mox)
    logout(nedOnThird)
end

-- Battle.net friends ------------------------------------------------------------------------------------

-- Quin and Rae are Battle.net friends, nothing else: no guild, group or WoW friend list in common, and their characters
-- live on servers that whispers don't cross. Battle.net carries their messages, and each confirms the other's character
-- by the GUID the game gives for a Battle.net friend.
do
    local quinAccount, raeAccount = account("Quin"), account("Rae")
    quinAccount.bnetFriends, raeAccount.bnetFriends = { raeAccount }, { quinAccount }
    local quinMain = character("Quin Main", "Player-2-00040001", MAGE)
    local raeMain = character("Rae Main", "Player-3-00040101", PRIEST)
    local quin = login(quinAccount, quinMain)
    slash(quin, "link")
    quin.ns.Identity.SetNickname("Quinny")
    clearLog()
    local rae = login(raeAccount, raeMain)
    slash(rae, "link")
    run(60)
    local quinId = quin.ns.Identity.Id()
    check(sent({ from = "Rae Main", type = "ANNOUNCE", distribution = "BNET" }) >= 1
        and sent({ from = "Quin Main", type = "GET", distribution = "BNET" }) >= 1
        and sent({ from = "Quin Main", type = "REC", distribution = "BNET" }) >= 1
        and sent({ distribution = "WHISPER" }) == 0,
        "Battle.net friends exchange announcements, GETs and RECs over Battle.net, never by whisper")
    check(state(rae, quinMain.guid) == "confirmed" and state(quin, raeMain.guid) == "confirmed"
        and rae.ns.People.Nickname(quinId) == "Quinny",
        "each confirms the other's character, by the GUID the game gives for a Battle.net friend")

    -- Quin turns the Friends scope off: a change of revision no longer goes to Rae.
    quin.ns.settings.scopes.friends = false
    clearLog()
    quin.ns.Identity.SetNickname("Quin")
    run(60)
    check(sent({ from = "Quin Main", distribution = "BNET" }) == 0, "without the Friends scope, nothing over Battle.net")
    quin.ns.settings.scopes.friends = true

    -- A Battle.net game account that isn't a friend's: its message is dropped.
    clearLog()
    rae.ns.Protocol.BnetMessageReceived("WhosWho", "2 HELLO -", 9999)
    check(rae.ns.Scopes.BnetSender(9999) == nil, "a message from a game account no friend plays on is dropped")
    logout(quin)
    logout(rae)
end

-- Linked accounts ---------------------------------------------------------------------------------------

-- Soma and Tam are the same player's accounts: no guild, group or friend list in common, every scope off.
do
    local somaAccount, tamAccount = account("Soma"), account("Tam")
    local somaMain = character("Soma Main", "Player-3-00050001", MAGE)
    local tamMain = character("Tam Main", "Player-3-00050002", ROGUE)
    local soma, tam = login(somaAccount, somaMain), login(tamAccount, tamMain)
    slash(soma, "link")
    slash(tam, "link")
    run(30)
    for _, session in ipairs({ soma, tam }) do
        session.ns.settings.scopes.guild, session.ns.settings.scopes.friends = false, false
        session.ns.settings.scopes.whispers, session.ns.settings.scopes.group = false, false
    end
    local somaId, tamId = soma.ns.Identity.Id(), tam.ns.Identity.Id()
    local somaCode, tamCode = soma.ns.Identity.LinkCode("Soma Main"), tam.ns.Identity.LinkCode("Tam Main")

    -- The settings stay open: nothing waits for them, or for the delays that gather messages.
    soma.ns.Protocol.LockSending()
    tam.ns.Protocol.LockSending()
    check(soma.ns.Identity.LinkWithCode(tamCode, false), "the main identity pastes the other account's code")
    clearLog()
    soma.ns.Protocol.ReachLinkedAccounts()
    run(1)
    check(sent({ from = "Soma Main", type = "ANNOUNCE", target = "Tam Main" }) == 1 and sent({ from = "Tam Main", type = "ANNOUNCE" }) == 0
        and sent({ from = "Tam Main", type = "GET" }) == 0 and tam.ns.People.Get(somaId) == nil
        and tam.ns.LinkedAccounts.Nickname(somaId) == nil,
        "before the other account pasted mine, my whisper is ignored")

    check(tam.ns.Identity.LinkWithCode(somaCode, true), "the other account pastes the main identity's code")
    tam.ns.Protocol.ReachLinkedAccounts()
    run(1)
    check(not soma.ns.LinkedAccounts.List()[1].waiting and not tam.ns.LinkedAccounts.List()[1].waiting,
        "once both pasted, each holds the other's record declaring the link, at once")
    check(soma.ns.Scopes.IsLinkedAccountCharacter("Tam Main") and not soma.ns.Scopes.Allows("Eve Main"),
        "my linked account is allowed, a stranger still isn't")
    soma.ns.Protocol.UnlockSending()
    tam.ns.Protocol.UnlockSending()
    run(30)

    -- The other account goes by my main identity's name, and is me.
    check(tam.ns.Identity.Nickname() == "Soma Main" and tam.ns.Identity.SignedRecord(true).nickname == "Soma Main",
        "the other account takes the name my main identity goes by, in its record too")
    check(soma.ns.LinkedAccounts.Nickname(tamId) == "Soma Main", "which the main identity then holds")
    check(soma.ns.People.Get(tamId) == nil and tam.ns.People.Get(somaId) == nil
        and soma.ns.People.Find(tamMain.guid) == nil, "each keeps the other's record, out of its People")
    check(soma.ns.Resolver.Resolve(tamMain.guid).nickname == "Soma Main", "its characters show my nickname")

    -- My main identity's change reaches the other account at once.
    soma.ns.Identity.SetNickname("Somnus")
    run(1)
    check(tam.ns.Identity.Nickname() == "Somnus" and soma.ns.LinkedAccounts.Nickname(tamId) == "Somnus",
        "a new nickname on the main identity follows on the other account, right away")

    -- Offline at the other's change: the next login reaches it.
    logout(tam)
    soma.ns.Identity.SetNickname("Somnia")
    run(30)
    tam = login(tamAccount, tamMain)
    run(1)
    check(tam.ns.Identity.Nickname() == "Somnia" and soma.ns.LinkedAccounts.Nickname(tamId) == "Somnia",
        "at login, the linked account's newer record comes")

    -- A new character of the main identity, linked while playing it: the other account hears at once.
    logout(soma)
    local somaAlt = character("Soma Alt", "Player-3-00050003", MAGE)
    soma = login(somaAccount, somaAlt)
    run(1)
    clearLog()
    soma.ns.Identity.Link(somaAlt.guid)
    run(1)
    check(sent({ from = "Soma Alt", type = "ANNOUNCE", target = "Tam Main" }) == 1, "linking a new character whispers the other account")
    check(tam.ns.LinkedAccounts.Characters(somaId)[somaAlt.guid] ~= nil, "which then holds it")
    check(sent({ from = "Tam Main", type = "ANNOUNCE", target = "Soma Alt" }) == 1,
        "and answers it once the record lists it")
    logout(soma)
    soma = login(somaAccount, somaMain)
    run(1)

    -- The character I play is unlinked: it says so at once, and its next link brings it back.
    clearLog()
    tam.ns.Identity.Unlink(tamMain.guid)
    run(1)
    check(sent({ from = "Tam Main", type = "NOID", target = "Soma Main" }) == 1 and sent({ from = "Tam Main", type = "ANNOUNCE" }) == 0,
        "unlinking the character I play whispers NOID to the linked account, nothing else")
    check(next(soma.ns.LinkedAccounts.Characters(tamId)) == nil and soma.ns.LinkedAccounts.Nickname(tamId) == "Somnia",
        "the linked account drops a last character, with no guild, group or friend in common, and keeps the account")
    tam.ns.Identity.Link(tamMain.guid)
    run(1)
    check(soma.ns.LinkedAccounts.Characters(tamId)[tamMain.guid] ~= nil,
        "linked again, it is back on the linked account, without being met")

    -- The main identity removes the account: a stranger again, which hears it at once.
    clearLog()
    soma.ns.Identity.RemoveAccount(tamId)
    check(soma.ns.Identity.AccountCharacters() == nil and not soma.ns.Scopes.Allows("Tam Main")
        and soma.ns.People.All()[tamId] ~= nil and soma.ns.LinkedAccounts.Nickname(tamId) == nil,
        "a removed account is a stranger again, back in my People")
    run(1)
    check(sent({ from = "Soma Main", type = "ANNOUNCE", target = "Tam Main" }) == 1
        and sent({ from = "Soma Main", type = "REC", target = "Tam Main" }) == 1 and tam.ns.LinkedAccounts.List()[1].waiting,
        "the removed account gets my announcement and, asking, my record, once: it waits for my main identity again")

    -- The other account ends the link too: its own nickname is back.
    tam.ns.Identity.SetNickname("Tammy")
    check(tam.ns.Identity.Nickname() == "Somnia", "a nickname set on the other account waits")
    tam.ns.Identity.SetPartOf(nil)
    check(tam.ns.Identity.AccountCharacters() == nil and tam.ns.Identity.Nickname() == "Tammy",
        "a main identity no longer declared is a stranger again, and my own nickname is back")
    check(tam.ns.Identity.SignedRecord(true).nickname == "Tammy", "in my record too")

    -- Linked again, then the other account ends the link: the main identity hears it at once.
    check(soma.ns.Identity.LinkWithCode(tamCode, false) and tam.ns.Identity.LinkWithCode(somaCode, true),
        "the two link again")
    run(1)
    check(not soma.ns.LinkedAccounts.List()[1].waiting, "each holding the other's record declaring the link")
    clearLog()
    tam.ns.Identity.SetPartOf(nil)
    run(1)
    check(sent({ from = "Tam Main", type = "ANNOUNCE", target = "Soma Main" }) == 1
        and sent({ from = "Tam Main", type = "REC", target = "Soma Main" }) == 1 and soma.ns.LinkedAccounts.List()[1].waiting,
        "the main identity gets the other account's record no longer declaring it, at once: it waits")

    -- Linked again, then Forget me on the other account: its character leaves the main identity's account at once.
    check(tam.ns.Identity.LinkWithCode(somaCode, true), "linked again")
    run(1)
    clearLog()
    tam.ns.Identity.Forget()
    run(1)
    check(sent({ from = "Tam Main", type = "NOID", target = "Soma Main" }) == 1
        and soma.ns.LinkedAccounts.Characters(tamId)[tamMain.guid] == nil,
        "Forget me on the other account whispers NOID: the main identity drops that character at once")
    logout(soma)
    logout(tam)
end

-- Another computer --------------------------------------------------------------------------------------

do
    -- The lines the session's diagnostic mode prints, turned on.
    local function diagnosticLines(session)
        local lines = {}
        session.env.print = function(...) lines[#lines + 1] = table.concat({ ... }, " ") end
        slash(session, "debug on")
        return lines
    end

    -- How many RECs carrying that identity's record went to that character, from that one when given.
    local function recordsSent(id, target, from)
        local count = 0
        for _, entry in ipairs(world.log) do
            if entry.type == "REC" and entry.target == target and (not from or entry.from == from)
                and entry.text:find("2 REC " .. id, 1, true) == 1 then
                count = count + 1
            end
        end
        return count
    end

    -- Whether one of the lines holds that text.
    local function hasLine(lines, text)
        for _, line in ipairs(lines) do
            if line:find(text, 1, true) then return true end
        end
        return false
    end

    -- Whether the session took that revision of its own record from its other computer, sent by that character.
    local function tookOwnRecord(lines, sender, revision)
        return hasLine(lines, ("My record from my other computer, from %s: revision %d,"):format(sender, revision))
    end

    -- Uma plays one account on two computers, each with its own saved data; Vic is a friend of both her characters.
    do
        local umaFirst, vicAccount = account("Uma"), account("Vic")
        local umaSecond = { name = "Uma", gameAccountID = umaFirst.gameAccountID }
        local umaMain = character("Uma Main", "Player-3-00060001", MAGE)
        local umaAlt = character("Uma Alt", "Player-3-00060002", PRIEST)
        local vicMain = character("Vic Main", "Player-3-00060003", WARRIOR)
        umaMain.friends, umaAlt.friends, vicMain.friends = { vicMain }, { vicMain }, { umaMain, umaAlt }

        local vic = login(vicAccount, vicMain)
        slash(vic, "link")
        run(30)
        local uma = login(umaFirst, umaMain)
        slash(uma, "link")
        run(30)
        local umaId = uma.ns.Identity.Id()
        check(holderId(vic, umaMain.guid) == umaId, "the first computer's identity reaches a friend")

        uma.ns.settings.tooltip.note.enable = false
        local code = uma.ns.Codec.TransferCode(uma.ns.Identity.Transfer(), uma.ns.settings)
        logout(uma)

        -- The second computer knows nothing of the first: a new identity, which takes the character it plays.
        uma = login(umaSecond, umaAlt)
        slash(uma, "link")
        run(30)
        local secondId = uma.ns.Identity.Id()
        check(secondId ~= umaId and holderId(vic, umaAlt.guid) == secondId, "the second computer's identity is another person")

        check(uma.ns.Codec.DecodeTransferCode("hello") == nil and uma.ns.Codec.DecodeTransferCode("WWC1:") == nil,
            "a text that isn't a code is refused")
        local transfer = uma.ns.Codec.DecodeTransferCode(" " .. code:sub(1, 7) .. "\n" .. code:sub(8) .. " ")
        check(transfer ~= nil, "a code is read whatever spaces and line breaks the copy added")
        check(uma.ns.Identity.Import(transfer.identity), "the second computer takes the identity")
        uma.ns.Store.ImportSettings(transfer.settings)
        uma = reload(uma)
        run(30)
        check(uma.ns.Identity.Id() == umaId and uma.ns.Identity.IsLinked(umaMain.guid) and uma.ns.Identity.IsLinked(umaAlt.guid),
            "after the reload, one identity with both characters")
        check(uma.ns.settings.tooltip.note.enable == false, "and the first computer's settings")
        check(holderId(vic, umaAlt.guid) == umaId and holderId(vic, umaMain.guid) == umaId
            and vic.ns.People.Get(secondId) == nil,
            "the friend sees one person again, and forgets the second identity once its character announced the first")
        logout(uma)

        -- The import gave the second computer one more revision, for the character linked only there. The first
        -- computer plays again: the friend holds that record, which lists both characters, and whispers it at once. The
        -- first computer merges it: the character linked only there is linked here too, said in chat, and the merged
        -- revision goes out at once.
        local importRevision = vic.ns.People.Get(umaId).signedRecord.rev
        clearLog()
        uma = login(umaFirst, umaMain)
        local lines = diagnosticLines(uma)
        run(1)
        check(recordsSent(umaId, "Uma Main", "Vic Main") == 1 and tookOwnRecord(lines, "Vic Main", importRevision)
            and uma.ns.Identity.IsLinked(umaAlt.guid) and hasLine(lines, "Uma Alt was linked on your other computer."),
            "an older revision announced: the friend whispers the record it holds at once, and the first computer merges it")
        check(uma.ns.Identity.Revision() > importRevision and sent({ from = "Uma Main", type = "ANNOUNCE", target = "Vic Main" }) == 2,
            "the merged revision, later than the record's, is announced at once")
        run(30)
        check(vic.ns.People.Get(umaId).signedRecord.rev == uma.ns.Identity.Revision()
            and vic.ns.People.Get(umaId).signedRecord.chars[umaAlt.guid] ~= nil, "the friend takes the merged record")

        -- A change on the first computer, then the second one plays: its revision is older, and the record the friend
        -- holds lists its character now.
        slash(uma, "nick Uma First")
        run(30)
        local firstRevision = uma.ns.Identity.Revision()
        logout(uma)
        clearLog()
        uma = login(umaSecond, umaAlt)
        lines = diagnosticLines(uma)
        run(30)
        check(recordsSent(umaId, "Uma Alt", "Vic Main") == 1 and tookOwnRecord(lines, "Vic Main", firstRevision)
            and uma.ns.Identity.Nickname() == "Uma First" and not hasLine(lines, "on your other computer."),
            "the second computer takes the first's later nickname, and links or unlinks nothing")
        slash(uma, "nick Uma Second")
        run(30)
        check(uma.ns.Identity.Revision() > firstRevision and vic.ns.People.Get(umaId).nickname == "Uma Second"
            and recordsSent(umaId, "Uma Alt", "Vic Main") == 1,
            "a later change on the second computer: the friend takes it, and sends nothing back, that record including the first's")
        logout(uma)

        -- The first computer takes that change and unlinks Uma Alt; the friend takes it, then is offline while the
        -- second computer, playing Uma Main, sets a nickname.
        logout(vic)
        vic = login(vicAccount, vicMain)
        run(30)
        uma = login(umaFirst, umaMain)
        run(30)
        uma.ns.Identity.Unlink(umaAlt.guid)
        run(30)
        local unlinkRevision = uma.ns.Identity.Revision()
        check(uma.ns.Identity.Nickname() == "Uma Second" and vic.ns.People.Get(umaId).signedRecord.rev == unlinkRevision
            and vic.ns.People.Get(umaId).signedRecord.chars[umaAlt.guid] == nil,
            "the first computer took the second's nickname; the friend takes its unlink")
        logout(uma)
        logout(vic)
        uma = login(umaSecond, umaMain)
        lines = diagnosticLines(uma)
        slash(uma, "nick Uma Fourth")
        run(30)

        -- Back online, the friend takes the second computer's record, which doesn't include the first's, and whispers
        -- that one back: the merge keeps both changes.
        clearLog()
        vic = login(vicAccount, vicMain)
        run(60)
        check(recordsSent(umaId, "Uma Main", "Vic Main") == 1 and tookOwnRecord(lines, "Vic Main", unlinkRevision),
            "a newer record that doesn't include the one held: the friend whispers that one back at once")
        check(not uma.ns.Identity.IsLinked(umaAlt.guid) and uma.ns.Identity.Nickname() == "Uma Fourth"
            and hasLine(lines, "Uma Alt was unlinked on your other computer."),
            "the merge keeps the first computer's unlink and the second's later nickname")
        check(vic.ns.People.Get(umaId).nickname == "Uma Fourth" and vic.ns.People.Get(umaId).signedRecord.chars[umaAlt.guid] == nil,
            "and the friend takes the merged record")
        logout(uma)
        logout(vic)
    end

    -- Lyn plays one account on two computers, in a guild with lists: Dov, an officer, Fen and Jem, members, hold her
    -- record.
    do
        local GUILD14 = 31000014
        local lynFirst = account("Lyn")
        local lynSecond = { name = "Lyn", gameAccountID = lynFirst.gameAccountID }
        local lynMain = character("Lyn Main", "Player-3-00070001", MAGE, GUILD14)
        local lynNew = character("Lyn New", "Player-3-00070003", ROGUE, GUILD14)
        local dov = login(account("Dov"), character("Dov Main", "Player-3-00070004", WARRIOR, GUILD14))
        local fen = login(account("Fen"), character("Fen Main", "Player-3-00070005", ROGUE, GUILD14))
        local jem = login(account("Jem"), character("Jem Main", "Player-3-00070006", MAGE, GUILD14))
        dov.character.rankIndex, fen.character.rankIndex, jem.character.rankIndex, lynMain.rankIndex = 1, 3, 3, 3
        slash(dov, "link")
        slash(fen, "link")
        slash(jem, "link")
        run(60)
        dov.ns.Protocol.ChangeGuildSettings({ enable = true, enforceLinking = false })
        run(10)

        local lyn = login(lynFirst, lynMain)
        slash(lyn, "link")
        run(60)
        logout(lyn)
        lyn = login(lynFirst, character("Lyn Alt", "Player-3-00070002", PRIEST, GUILD14))
        slash(lyn, "link")
        run(60)
        local lynId = lyn.ns.Identity.Id()
        local code = lyn.ns.Codec.TransferCode(lyn.ns.Identity.Transfer(), lyn.ns.settings)
        logout(lyn)

        -- The second computer takes the identity, then links a character only it plays.
        lynNew.rankIndex = 3
        lyn = login(lynSecond, lynNew)
        check(lyn.ns.Identity.Import(lyn.ns.Codec.DecodeTransferCode(code).identity), "the second computer takes the identity")
        lyn = reload(lyn)
        clearLog()
        slash(lyn, "link")
        run(60)
        local secondRevision = lyn.ns.Identity.Revision()
        check(dov.ns.People.Get(lynId).signedRecord.rev == secondRevision and recordsSent(lynId, "Lyn New") == 0,
            "the members take its record, which includes the one they held: nothing goes back")
        logout(lyn)

        -- The first computer plays again: the members hold a later record, the second computer's, which lists its
        -- character. Each waits its own random time: Dov the shortest, Fen 10 seconds, Jem the longest.
        local function shortest(low) return low end
        dov.env.fastrandom = shortest
        fen.env.fastrandom = function() return 10 end
        jem.env.fastrandom = function(_, high) return high end
        clearLog()
        lyn = login(lynFirst, lynMain)
        local lines = diagnosticLines(lyn)
        run(1)
        check(recordsSent(lynId, "Lyn Main") == 0,
            "the first computer announces an older revision on the guild: the members holding a later one wait")
        run(2)
        check(recordsSent(lynId, "Lyn Main", "Dov Main") == 1 and tookOwnRecord(lines, "Dov Main", secondRevision)
            and lyn.ns.Identity.IsLinked(lynNew.guid) and hasLine(lines, "Lyn New was linked on your other computer."),
            "the shortest wait ends first: that member whispers the second computer's record, which the first merges")
        run(30)
        check(recordsSent(lynId, "Lyn Main") == 1 and dov.ns.People.Get(lynId).signedRecord.rev == lyn.ns.Identity.Revision(),
            "the merged revision, announced at once, drops the other members' answers, and they take its record")
        slash(lyn, "nick Lyn First")
        run(30)
        logout(lyn)

        -- The second computer plays, and sets its guild nickname at once: that announcement drops the answers to its
        -- older one, and its record, which doesn't include the first computer's last one, makes the members send that
        -- one back, each after its wait. Dov's ends first, and the merge, announced at once, drops the others.
        clearLog()
        lyn = login(lynSecond, lynNew)
        lyn.ns.settings.advanced.revisionWaitSeconds = 0
        lyn.ns.Identity.SetGuildNickname(GUILD14, "Lynnie")
        run(60)
        check(recordsSent(lynId, "Lyn New") == 1 and recordsSent(lynId, "Lyn New", "Dov Main") == 1,
            "only the member whose wait ends first sends the first computer's record back")
        check(lyn.ns.Identity.Nickname() == "Lyn First" and lyn.ns.Identity.GuildNickname(GUILD14) == "Lynnie"
            and dov.ns.People.Get(lynId).signedRecord.nickname == "Lyn First"
            and dov.ns.People.Get(lynId).signedRecord.guild.nickname == "Lynnie",
            "the merge keeps the first computer's nickname and the second's guild nickname, and the members take it")
        logout(lyn)

        -- The second computer links a character only it plays, and logs out before announcing it: the members hold no
        -- record listing it. The first computer, answered, takes the second's record, then unlinks Lyn Alt.
        lyn = login(lynSecond, character("Lyn Fresh", "Player-3-00070007", WARRIOR, GUILD14))
        slash(lyn, "link")
        logout(lyn)
        lyn = login(lynFirst, lynMain)
        run(30)
        lyn.ns.Identity.Unlink("Player-3-00070002")
        run(30)
        local unlinkRevision = lyn.ns.Identity.Revision()
        check(lyn.ns.Identity.GuildNickname(GUILD14) == "Lynnie" and dov.ns.People.Get(lynId).signedRecord.rev == unlinkRevision,
            "the first computer took the second's guild nickname; the members take its unlink")
        logout(lyn)

        -- The second computer plays that character: the members' record doesn't list it, so none answers its
        -- announcement. The guild's list holds a newer revision of mine: it asks a member holding the list for its own
        -- ID, and merges the record, its notice turned off. The character linked after the record it includes stays.
        clearLog()
        lyn = login(lynSecond, world.characters["Lyn Fresh"])
        lyn.env.fastrandom = shortest
        lyn.ns.settings.otherComputerNotice.enable = false
        lines = diagnosticLines(lyn)
        run(60)
        check(sent({ from = "Lyn Fresh", text = "2 GET " .. lynId, target = "Dov Main" }) == 1
            and recordsSent(lynId, "Lyn Fresh", "Dov Main") == 1 and tookOwnRecord(lines, "Dov Main", unlinkRevision),
            "a guild list holding a newer revision of mine: I ask a member holding it for my own ID, and it gives my record")
        check(not lyn.ns.Identity.IsLinked("Player-3-00070002") and lyn.ns.Identity.IsLinked(lyn.character.guid)
            and not hasLine(lines, "on your other computer."),
            "the merge unlinks Lyn Alt, keeps the character linked only here, and says nothing with the notice turned off")
        logout(lyn)
        logout(dov)
        logout(fen)
        logout(jem)
        logout(jem)
    end
end

-- Payload limits ----------------------------------------------------------------------------------------

do
    local Codec, before, id = ann.ns.Codec, unpackedCount, ann.ns.Identity.Id()
    local rec, gset, glist = "2 REC " .. id .. " 1 : ", "2 GSET 7 1 : ", "2 GLIST 7 1 9f2c41ab : "
    check(Codec.Decode(rec .. ("x"):rep(34817)) == nil and Codec.Decode(gset .. ("x"):rep(34817)) == nil
        and Codec.Decode(glist .. ("x"):rep(131073)) == nil and unpackedCount == before,
        "a payload over its limit is refused before unpacking: 34 KB for a REC or a GSET (32 KB signed, and a margin), 128 KB for a GLIST")
    Codec.Decode(rec .. ("x"):rep(34816))
    Codec.Decode(glist .. ("x"):rep(131072))
    check(unpackedCount == before + 2, "one at its limit is unpacked")
end

if failures > 0 then
    print(("%d of %d checks FAILED"):format(failures, checks))
    os.exit(1)
end
print(("ALL %d COMM CHECKS PASSED"):format(checks))
