local _, ns = ...
---@cast ns WhosWho.Namespace

local L = ns.L
local issecretvalue = issecretvalue or function() return false end
local Lists = ns.Lists
local PersonBrowser = ns.PersonBrowser

-- My guild as Who's Who shows it, for the Guild tab and the game's guild window: its members from the roster, one row
-- per identity, the selected identity's detail and the sharing line.
---@class WhosWho.GuildRoster
local GuildRoster = {}
ns.GuildRoster = GuildRoster

local Identity, People = ns.Identity, ns.People

-- Class IDs by the class file name the roster gives, filled at first use.
---@type table<string, integer>?
local classIdByFile
-- Past it, no class ID is looked for: the scan below always ends.
local HIGHEST_CLASS_ID = 100

-- Class IDs have gaps (checked in game: 9 classes, Druid's ID 11), so they are scanned until every class is found.
local function classIdOf(classFile)
    if not classIdByFile then
        classIdByFile = {}
        local found, classCount = 0, GetNumClasses()
        for classID = 1, HIGHEST_CLASS_ID do
            if found == classCount then break end
            local _, file = GetClassInfo(classID)
            if file then
                classIdByFile[file] = classID
                found = found + 1
            end
        end
    end
    return classIdByFile[classFile]
end

---A member of my guild, as the roster shows it.
---@class WhosWho.GuildMember
---@field guid string
---@field name string
---@field classID integer?
---@field level integer
---@field online boolean
---@field zone string?
---@field rank string
---@field rankIndex integer 0 for the guild master, higher for lower ranks
---@field lastOnline number? seconds since the member was last online; nil while online or not known

---The members of my guild, from the roster.
---@return WhosWho.GuildMember[]
function GuildRoster.Members()
    local members = {}
    for i = 1, GetNumGuildMembers() do
        local name, rank, rankIndex, level, _, zone, _, _, online, _, classFile = GetGuildRosterInfo(i)
        local guid = select(17, GetGuildRosterInfo(i))
        local secret = issecretvalue(name) or issecretvalue(guid) or issecretvalue(level) or issecretvalue(online)
            or issecretvalue(classFile)
        if name and guid and not secret then
            local lastOnline
            if not online then
                local years, months, days, hours = GetGuildRosterLastOnline(i)
                if years then lastOnline = ((((years * 12 + months) * 30 + days) * 24) + hours) * 3600 end
            end
            members[#members + 1] = {
                guid = guid, name = name, classID = classIdOf(classFile), level = level, online = online == true,
                zone = zone, rank = rank, rankIndex = rankIndex, lastOnline = lastOnline,
            }
        end
    end
    return members
end

-- My own identity ---------------------------------------------------------------------------------

---One of my accounts as my guild sees it.
---@class WhosWho.OwnGuildAccount
---@field record WhosWho.IdentityRecord
---@field chars table<string, WhosWho.Character> by GUID

-- My accounts as my guild sees them, the main identity's first: my record as most of my guild's members get it
-- (Scopes.GuildMembersContent; while they get none, my record with its general part), with its characters; and each
-- linked account that declares the link back, with its characters in my guild, as the record I hold lists them.
---@return WhosWho.OwnGuildAccount[]
local function ownAccounts()
    local general, clubId, ruleset = ns.Scopes.GuildMembersContent()
    local record = Identity.UnsignedRecord(general or not clubId, clubId, ruleset)
    local accounts = { { record = record, chars = record.chars } }
    for _, account in ipairs(ns.LinkedAccounts.List()) do
        if not account.waiting then
            local chars = {}
            for guid, character in pairs(ns.LinkedAccounts.Characters(account.id)) do
                if ns.Scopes.GuildRankIndex(guid) then chars[guid] = character end
            end
            local linked = { record = ns.LinkedAccounts.Record(account.id), chars = chars }
            if account.id == Identity.PartOf() then
                table.insert(accounts, 1, linked)
            else
                accounts[#accounts + 1] = linked
            end
        end
    end
    return accounts
end

-- Every character of my accounts, by GUID.
---@param accounts WhosWho.OwnGuildAccount[]
local function ownCharactersOf(accounts)
    local characters = {}
    for _, account in ipairs(accounts) do
        for guid, character in pairs(account.chars) do characters[guid] = character end
    end
    return characters
end

-- The name my guild's members show me under: my main identity's nickname there, otherwise the name of its main they
-- see.
---@param accounts WhosWho.OwnGuildAccount[]
local function ownNickname(accounts)
    local record, clubId = accounts[1].record, Identity.GuildId(UnitGUID("player"))
    return ns.Record.ShownNickname(record, clubId) or record.chars[ns.Record.ShownMain(record, clubId)].name
end

-- My own identity's row: the characters my guild gets, the one I play online.
---@param accounts WhosWho.OwnGuildAccount[]
---@return WhosWho.PersonListEntry
local function ownListEntry(accounts)
    local ownCharacterGuid, ownCharacters = UnitGUID("player"), Identity.Characters()
    local characterCount, lastSeen, onlineCharacter = 0, nil, nil
    for guid, character in pairs(ownCharactersOf(accounts)) do
        characterCount = characterCount + 1
        local seen = ownCharacters[guid] and ownCharacters[guid].lastSeen
        if seen and (not lastSeen or seen > lastSeen) then lastSeen = seen end
        if guid == ownCharacterGuid then
            onlineCharacter = { guid = guid, name = character.name, classID = character.classID }
        end
    end
    return {
        id = Identity.Id(), nickname = ownNickname(accounts), source = "confirmed", characterCount = characterCount,
        lastSeen = lastSeen, online = onlineCharacter ~= nil, onlineCharacter = onlineCharacter,
    }
end

---@param accounts WhosWho.OwnGuildAccount[]
---@return WhosWho.PersonDetail
local function ownDetail(accounts)
    local ownCharacterGuid, ownCharacters = UnitGUID("player"), Identity.Characters()
    local onlineGuids = ns.Scopes.OnlineGuids()
    local mainGuid = ns.Record.ShownMain(accounts[1].record, Identity.GuildId(ownCharacterGuid))
    local characters = {}
    for guid, character in pairs(ownCharactersOf(accounts)) do
        local ownCharacter = ownCharacters[guid] or {}
        characters[#characters + 1] = {
            guid = guid,
            name = character.name, classID = character.classID, state = "confirmed", main = guid == mainGuid,
            online = guid == ownCharacterGuid or onlineGuids[guid] == true, lastSeen = ownCharacter.lastSeen,
            level = ownCharacter.level, ruleset = character.ruleset,
        }
    end
    PersonBrowser.SortCharacters(characters)
    return {
        nickname = ownNickname(accounts), source = "confirmed", characters = characters, id = Identity.Id(),
    }
end

-- Whether the search text, lowercased, is in my nickname or the name of a character my guild gets.
---@param accounts WhosWho.OwnGuildAccount[]
local function ownMatchesSearch(accounts, text)
    if text == "" or ownNickname(accounts):lower():find(text, 1, true) then return true end
    for _, character in pairs(ownCharactersOf(accounts)) do
        if character.name:lower():find(text, 1, true) then return true end
    end
    return false
end

-- Requests ---------------------------------------------------------------------------------------

---A request of my guild to a member, as the trusted ranks see it.
---@class WhosWho.ShownGuildRequest
---@field clubId integer
---@field id string the member's identity ID
---@field kind "nickname"|"main"
---@field member string the member's nickname
---@field asked string what was asked, with its colour codes
---@field now string? what the member shows now, with its colour codes; nil once done
---@field by string the nickname of the officer who asked
---@field at integer server time when it was asked
---@field done boolean

-- The kinds this version shows, in their order.
local REQUEST_KINDS = { "nickname", "main" }

-- A character of the person in its class colour: as I hold it, otherwise as its record lists it.
local function characterName(person, guid)
    local character = person.chars[guid] or person.signedRecord.chars[guid]
    return character and Lists.ClassColoredName(character.name, character.classID) or ""
end

-- The requests of my guild's record about a member whose record I hold, done when the member shows what was asked.
---@return WhosWho.ShownGuildRequest[]
local function requestsOf(clubId, id)
    local guildRecord, person = ns.GuildRecord.Held(clubId, id), People.Get(id)
    local requests = {}
    if not (guildRecord and guildRecord.requests and person and person.signedRecord) then return requests end
    for _, kind in ipairs(REQUEST_KINDS) do
        local request = guildRecord.requests[kind]
        if request then
            local by = request.by == Identity.Id() and Identity.Nickname() or People.Nickname(request.by)
            local shown = {
                clubId = clubId, id = id, kind = kind, member = People.Nickname(id), at = request.at,
                by = by or L["An officer"],
            }
            if kind == "nickname" then
                local nickname = People.IdentityNickname(id)
                shown.done = nickname == request.value
                shown.asked = L["Nickname %s"]:format(HIGHLIGHT_FONT_COLOR:WrapTextInColorCode(request.value))
                shown.now = not shown.done and nickname or nil
            else
                shown.done = person.main == request.value
                shown.asked = L["Main %s"]:format(characterName(person, request.value))
                shown.now = not shown.done and characterName(person, person.main) or nil
            end
            requests[#requests + 1] = shown
        end
    end
    return requests
end

---Every request of my guild, the ones not done first, then the most recent first; nil outside the trusted ranks.
---@return WhosWho.ShownGuildRequest[]?
function GuildRoster.AllRequests()
    if not ns.Protocol.CanChangeGuildRecords() then return nil end
    local clubId = Identity.GuildId(UnitGUID("player"))
    local requests = {}
    for id in pairs(ns.data.guildRecords[clubId] or {}) do
        for _, request in ipairs(requestsOf(clubId, id)) do requests[#requests + 1] = request end
    end
    table.sort(requests, function(a, b)
        if a.done ~= b.done then return not a.done end
        if a.at ~= b.at then return a.at > b.at end
        return a.id .. a.kind < b.id .. b.kind
    end)
    return requests
end

-- Whether a member has a request not done yet, for the trusted ranks.
local function hasOpenRequest(clubId, id)
    for _, request in ipairs(requestsOf(clubId, id)) do
        if not request.done then return true end
    end
    return false
end

-- Rows -------------------------------------------------------------------------------------------

---A row of my guild's list: a person's row, with the member it shows in the game's guild window.
---@class WhosWho.GuildRosterEntry: WhosWho.PersonListEntry
---@field member WhosWho.GuildMember the character played, else the main, else the first met; or the unknown character

---The identities of my guild's characters held as counts, as the Guild tab's header shows them.
---@class WhosWho.GuildCounts
---@field main integer
---@field alt integer
---@field unknown integer

---A row for each person with a character in my guild, mine when my main is in it, and one for each character no
---identity holds, mine my guild doesn't get included, with the search applied. A player's joined accounts are one
---person (People.Shown): the row stands on the main identity's main, otherwise on the main of a joined account in my
---guild, otherwise on the first of the person's characters in it by name.
---@param text string the search, lowercased
---@param members WhosWho.GuildMember[] the roster, from GuildRoster.Members
---@return WhosWho.GuildRosterEntry[] entries
---@return WhosWho.GuildCounts counts over the whole roster, the search left aside
function GuildRoster.Entries(text, members)
    local onlineGuids = ns.Scopes.OnlineGuids()
    local trusted, clubId = ns.Protocol.CanChangeGuildRecords(), Identity.GuildId(UnitGUID("player"))
    local rosterGuids = {}
    for _, member in ipairs(members) do rosterGuids[member.guid] = true end

    local ownAccountList = ownAccounts()
    local ownCharacters, ownMainGuid = ownCharactersOf(ownAccountList), nil
    for _, account in ipairs(ownAccountList) do
        local mainGuid = ns.Record.ShownMain(account.record, clubId)
        if not ownMainGuid and rosterGuids[mainGuid] then ownMainGuid = mainGuid end
    end
    -- The main each person's row stands on, and the account holding it: the main identity's, otherwise the joined
    -- account's with the lowest ID; without a main in my guild, the first of the person's characters in it by name.
    local rowMainById, rowAccountById = {}, {}
    for _, member in ipairs(members) do
        local account = People.Find(member.guid)
        if account and member.guid == account.main then
            local id = People.JoinedMainId(account.id) or account.id
            local kept = rowAccountById[id]
            if not kept or (kept ~= id and (account.id == id or account.id < kept)) then
                rowMainById[id], rowAccountById[id] = member.guid, account.id
            end
        end
    end
    local firstById = {}
    for _, member in ipairs(members) do
        local account = People.Find(member.guid)
        local id = account and (People.JoinedMainId(account.id) or account.id)
        if id and not rowMainById[id] and (not firstById[id] or member.name < firstById[id].name) then
            firstById[id] = member
        end
    end
    for id, member in pairs(firstById) do rowMainById[id] = member.guid end

    local entries, counts = {}, { main = 0, alt = 0, unknown = 0 }
    -- The member each identity's row shows: the one online, else its main, else the first met.
    local memberById = {}
    local function keepMember(id, member, isMain)
        local kept = memberById[id]
        if not kept or (member.online and not kept.online) or (isMain and not kept.online) then
            memberById[id] = member
        end
    end
    for _, member in ipairs(members) do
        local guid = member.guid
        local account = People.Find(guid)
        local entry
        if ownCharacters[guid] then
            keepMember(Identity.Id(), member, guid == ownMainGuid)
            if guid ~= ownMainGuid then
                counts.alt = counts.alt + 1
            else
                counts.main = counts.main + 1
                if ownMatchesSearch(ownAccountList, text) then entry = ownListEntry(ownAccountList) end
            end
        elseif account then
            local id = People.JoinedMainId(account.id) or account.id
            keepMember(id, member, guid == rowMainById[id])
            if guid ~= rowMainById[id] then
                counts.alt = counts.alt + 1
            else
                counts.main = counts.main + 1
                local person = People.Shown(id)
                if Lists.MatchesSearch(person, text) then
                    entry = PersonBrowser.ListEntry(person, onlineGuids)
                    entry.openRequest = trusted and hasOpenRequest(clubId, id)
                    -- The nickname mine replaces, after mine.
                    local baseNickname = PersonBrowser.BaseNickname(person)
                    entry.nicknameAside = baseNickname and GRAY_FONT_COLOR:WrapTextInColorCode(baseNickname)
                end
            end
        else
            counts.unknown = counts.unknown + 1
            if text == "" or member.name:lower():find(text, 1, true) then
                entry = {
                    nickname = member.name, source = "unconfirmed", characterCount = 1, online = member.online,
                    member = member,
                    unknownCharacter = {
                        guid = guid, name = member.name,
                        newCharacter = member.classID and {
                            name = member.name, classID = member.classID, level = member.level,
                            ruleset = Identity.Ruleset(UnitGUID("player")),
                        },
                    },
                }
            end
        end
        if entry then entries[#entries + 1] = entry end
    end
    for _, entry in ipairs(entries) do
        if entry.id then entry.member = memberById[entry.id] end
    end
    return entries, counts
end

-- Detail -----------------------------------------------------------------------------------------

-- The players whose own record holds characters of my guild's identity, each with them, by nickname; nil for none.
---@return WhosWho.PlayerClaim[]?
local function playerClaims(clubId, id)
    local claimed = ns.GuildRecord.ClaimedByPlayers(clubId)[id]
    if not claimed then return nil end
    local recordChars = ns.GuildRecord.Held(clubId, id).chars
    local guidsByPlayer = {}
    for guid, playerId in pairs(claimed) do
        local guids = guidsByPlayer[playerId] or {}
        guidsByPlayer[playerId] = guids
        guids[#guids + 1] = guid
    end
    local claims = {}
    for playerId, guids in pairs(guidsByPlayer) do
        local names = {}
        for i, guid in ipairs(guids) do names[i] = recordChars[guid].name end
        table.sort(names)
        claims[#claims + 1] = {
            playerId = playerId, nickname = People.Nickname(playerId), characters = table.concat(names, ", "),
            guids = guids,
        }
    end
    table.sort(claims, function(a, b) return a.nickname < b.nickname end)
    return claims
end

---The detail of a person (People.Shown), or of my own identity as my guild gets it; nil for an identity I don't hold.
---The guild's view: the guild's nickname and Unlink, for an officer on one of my guild's identities; nothing of mine.
---@param id string
---@return WhosWho.PersonDetail?
function GuildRoster.Detail(id)
    if id == Identity.Id() then return ownDetail(ownAccounts()) end
    local person = People.Shown(id)
    if not person then return nil end
    local detail = PersonBrowser.PersonDetail(person, ns.Scopes.OnlineGuids())
    local clubId = Identity.GuildId(UnitGUID("player"))
    local guildIdentity = person.madeByGuild ~= nil and person.madeByGuild == clubId
    detail.changes = guildIdentity and ns.Protocol.CanChangeGuildRecords() and "guild" or nil
    if detail.changes == "guild" then detail.claims = playerClaims(clubId, id) end
    if ns.Protocol.CanChangeGuildRecords() then
        local requests = requestsOf(clubId, id)
        detail.requests = requests[1] and requests or nil
    end
    return detail
end

-- Sharing ----------------------------------------------------------------------------------------

---The sharing line: my answer to my guild's rule while it enforces linking, otherwise the Guild scope; with the
---action that changes it when there is one.
---@return string text with its colour codes
---@return string? buttonLabel
---@return fun()? action
function GuildRoster.Sharing()
    local guid = UnitGUID("player")
    local answer = ns.Scopes.GuildRuleAnswer()
    local text, button, action
    if answer == "accepted" then
        local allLinked = Identity.AllLinkedInGuild(Identity.GuildId(guid), Identity.Ruleset(guid))
        text = allLinked and L["your characters here are linked and shared with the guild."]
            or L["your characters here are shared with the guild without being linked."]
    elseif answer == "refused" then
        text = ORANGE_FONT_COLOR:WrapTextInColorCode(L["you refused, so Who's Who shares nothing with this guild."])
        button, action = L["Change"], ns.IdentityDialogs.ShowGuildRule
    elseif answer == "unanswered" then
        text = YELLOW_FONT_COLOR:WrapTextInColorCode(L["you haven't answered yet, so Who's Who shares nothing with this guild."])
        button, action = L["Answer"], ns.IdentityDialogs.ShowGuildRule
    elseif Identity.LinkedCount() == 0 then
        text = L["Nothing is shared with this guild: no character is linked to your identity."]
        button, action = L["Link"], ns.IdentityDialogs.AskToLink
    elseif ns.Scopes.Get("guild") then
        text = L["Your identity is shared with this guild's members."]
    else
        text = L["Your identity isn't shared with this guild: sharing with your guild is off."]
        button, action = L["Share"], function() ns.Scopes.Set("guild", true) end
    end
    if answer then text = NORMAL_FONT_COLOR:WrapTextInColorCode(L["Requires linking:"]) .. " " .. text end
    return text, button, action
end

-- Export -----------------------------------------------------------------------------------------

-- The CSV's header, fixed whatever the game's language.
local EXPORT_COLUMNS = {
    "Identity ID", "Nickname", "Character", "GUID", "Class", "Level", "Rank", "Last seen", "Reached max level", "State",
    "Main", "Added by officer",
}

-- A value as a CSV field: empty for nil, quoted when it holds a comma, a quote or a line break, its quotes doubled.
local function csvField(value)
    if value == nil then return "" end
    local text = tostring(value)
    if not text:find('[,"\r\n]') then return text end
    return '"' .. (text:gsub('"', '""')) .. '"'
end

-- A time from time() as local date and time, to the minute.
local function csvDate(seconds)
    return seconds and date("%Y-%m-%d %H:%M", seconds)
end

---My guild's roster as CSV: the header, then a line per member, by nickname, each identity's main first, then its other
---characters by name; the members no identity holds last, by name. Identities, nicknames and mains as my guild's members
---see them (a player's joined accounts under the main identity's ID); nothing I keep for myself.
---@param members WhosWho.GuildMember[] the roster, from GuildRoster.Members
---@return string
function GuildRoster.Csv(members)
    local clubId, now = Identity.GuildId(UnitGUID("player")), time()
    local accounts = ownAccounts()
    local ownCharacters = ownCharactersOf(accounts)
    local ownId, ownMainGuid = accounts[1].record.id, ns.Record.ShownMain(accounts[1].record, clubId)

    local rows = {}
    for _, member in ipairs(members) do
        local guid = member.guid
        local row = { member = member, main = false }
        local account, character = People.Find(guid)
        if ownCharacters[guid] then
            row.id, row.nickname, row.state = ownId, ownNickname(accounts), "confirmed"
            row.main, row.maxLevelAt = guid == ownMainGuid, ownCharacters[guid].maxLevelAt
        elseif account then
            row.id = People.JoinedMainId(account.id) or account.id
            row.nickname, row.state = People.IdentityNickname(row.id), character.state
            row.main = guid == People.Shown(row.id).main
            local listed = account.signedRecord and account.signedRecord.chars[guid]
            row.maxLevelAt = listed and listed.maxLevelAt
        end
        rows[#rows + 1] = row
    end

    table.sort(rows, function(a, b)
        if (a.id == nil) ~= (b.id == nil) then return a.id ~= nil end
        if a.id ~= b.id then
            if a.nickname ~= b.nickname then return (a.nickname or "") < (b.nickname or "") end
            return a.id < b.id
        end
        if a.main ~= b.main then return a.main end
        return a.member.name < b.member.name
    end)

    local lines = { table.concat(EXPORT_COLUMNS, ",") }
    for _, row in ipairs(rows) do
        local member = row.member
        local lastSeen = member.online and now or member.lastOnline and now - member.lastOnline
        local fields = {
            row.id, row.nickname, member.name, member.guid, member.classID and GetClassInfo(member.classID),
            member.level, member.rank, csvDate(lastSeen), csvDate(row.maxLevelAt), row.state, row.main,
            row.state == "guild",
        }
        for i = 1, #EXPORT_COLUMNS do fields[i] = csvField(fields[i]) end
        lines[#lines + 1] = table.concat(fields, ",")
    end
    return table.concat(lines, "\n")
end
