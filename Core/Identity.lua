local _, ns = ...
---@cast ns WhosWho.Namespace
local Crypto = ns.Crypto

---@class WhosWho.Identity
local Identity = {}
ns.Identity = Identity

-- Data -------------------------------------------------------------------------------------------

---Saved as ns.data.identity.
---@class WhosWho.IdentityData
---@field id string? public key, 64 hex characters
---@field seed string? private key, 64 hex characters
---@field rev integer
---@field nickname string? override; the main character's name is shown otherwise
---@field nicknameAt integer? server time when I last set or removed the nickname
---@field main string? GUID of the main character, always a linked one
---@field mainAt integer? server time when the main last changed
---@field chars table<string, WhosWho.OwnCharacter> by GUID
---@field accounts table<string, true>? by identity ID: my other accounts, when this is my main identity
---@field partOf string? the ID of my main identity, when this is another of my accounts
---@field mainIdentityNickname string? on another of my accounts, what my main identity goes by, from its record: it stands for my nickname
---@field accountCharacters table<string, string>? by identity ID: the character the link code of that account named; never sent
---@field signatures table<string, string>? the current revision's records' signatures, by SHA-512 (hex) of their bytes
---@field enforcedLinkingOptIns table<integer, boolean>? by club ID, my answer to a guild enforcing linking: true opts in
---@field guilds table<integer, WhosWho.OwnGuildEntry>? by club ID: what I say in that guild, in its members' record
---@field lastLogout { guid: string, at: number }? the account's last logout or /reload: the character, and when (time())
---@field lastBroadcastRevision integer? the revision my last announcement to every audience that answers a GET carried
---@field basedOn integer? my other computer's revision this identity includes: the last record merged, or the code's

---@class WhosWho.OwnCharacter: WhosWho.Character
---@field linked boolean? nil until the character is registered in the identity, linked or not
---@field level integer? at the end of the last session; nil until played on this computer (my other computer linked it)
---@field lastSeen number? seconds, from time(): end of the last session (or its start, after a crash); nil the same way
---@field guild WhosWho.OwnCharacterGuild? the character's guild
---@field linkedAt integer? server time when it was last linked
---@field removedAt number? server time when it was unlinked after being linked; it declares no identity (NOID)
---@field loggedInAt number? seconds, from time(): when its current or last session started; a /reload keeps it

---@class WhosWho.OwnCharacterGuild
---@field id integer? club ID (C_Club.GetGuildClubId), nil until the game gives it after joining
---@field name string? the guild's name, as last seen
---@field joinedAt number? seconds, from time(): when the character joined it, unknown for a guild it was in before

---What I say in one guild, which its members get in my record (Record: the guild's entry).
---@class WhosWho.OwnGuildEntry
---@field main string? GUID of the character of mine in that guild it shows me under, as I chose
---@field mainAt integer? server time when I last chose that character
---@field nickname string? my nickname in that guild
---@field nicknameAt integer? server time when I last set or removed my nickname in that guild
---@field answered table<string, integer>? by request kind: when the guild's request I last answered was made; never sent

---@return WhosWho.IdentityData
local function data()
    return ns.data.identity
end

---@type fun()[]
local revisionListeners = {}

local function revisionChanged()
    for _, listener in ipairs(revisionListeners) do listener() end
end

-- Server time: of two computers playing the account, the one that changed it last has the higher revision.
local function nextRevision()
    local identity = data()
    identity.rev = math.max(GetServerTime(), identity.rev + 1)
    identity.signatures = nil
    revisionChanged()
end

-- Keys -------------------------------------------------------------------------------------------

-- WoW has no secure random source for add-ons: the seed hashes values that differ on every machine and moment.
local function entropy()
    local x, y = GetCursorPosition()
    local parts = {
        tostring(debugprofilestop()), tostring(GetTime()), tostring(time()), tostring(GetServerTime()),
        tostring(collectgarbage("count")), tostring({}), tostring(UnitGUID("player")), tostring(x), tostring(y),
    }
    for _ = 1, 16 do parts[#parts + 1] = tostring(fastrandom(0, 2147483647)) end
    return table.concat(parts, "|")
end

---Creates the account's key pair if there is none yet.
function Identity.EnsureKeys()
    local identity = data()
    if identity.id then return end
    local seed = Crypto.SHA512(entropy()):sub(1, 32)
    identity.seed = Crypto.ToHex(seed)
    identity.id = Crypto.ToHex(Crypto.Ed25519.PublicKey(seed))
end

---@return string? id
function Identity.Id()
    return data().id
end

-- Characters -------------------------------------------------------------------------------------

---Records one of this account's characters at login, or refreshes a known one.
---A name change keeps the GUID; a dead Hardcore character moves to another ruleset; a race change service changes the
---race, which characters saved before it was recorded get at their next login.
---@param guid string
---@param name string "First Surname"
---@param ruleset WhosWho.Ruleset
---@param classID integer never changes
---@param raceID integer? nil when the game doesn't give it
---@param level integer
function Identity.Refresh(guid, name, ruleset, classID, raceID, level)
    local identity = data()
    local character = identity.chars[guid]
    if not character then
        identity.chars[guid] = {
            name = name, ruleset = ruleset, classID = classID, raceID = raceID, level = level, lastSeen = time(),
        }
        return
    end

    Identity.Seen(guid, level)
    raceID = raceID or character.raceID
    if character.name == name and character.ruleset == ruleset and character.raceID == raceID then return end
    character.name, character.ruleset, character.raceID = name, ruleset, raceID
    if Identity.AnnouncedRevision(guid) then nextRevision() end
end

---The character reached the highest level the game allows: when, in its record.
---@param guid string
function Identity.ReachedMaxLevel(guid)
    local character = data().chars[guid]
    if not character then return end
    character.maxLevelAt = time()
    if Identity.AnnouncedRevision(guid) then nextRevision() end
end

---Refreshes the level and last seen time of one of this account's characters; does not change the record.
---@param guid string
---@param level integer
function Identity.Seen(guid, level)
    local character = data().chars[guid]
    if not character then return end
    character.level, character.lastSeen = level, time()
end

---PLAYER_ENTERING_WORLD on a login, not on a /reload: the start of the character's session.
---@param guid string
function Identity.LoggedIn(guid)
    local character = data().chars[guid]
    if character then character.loggedInAt = time() end
end

---When the character's current or last session started, in seconds from time().
---@param guid string
---@return number? loggedInAt
function Identity.LoggedInAt(guid)
    local character = data().chars[guid]
    return character and character.loggedInAt
end

---PLAYER_LOGOUT (a logout or a /reload): the account's last logout.
---@param guid string
function Identity.LoggedOut(guid)
    data().lastLogout = { guid = guid, at = time() }
end

---@return { guid: string, at: number }? lastLogout
function Identity.LastLogout()
    return data().lastLogout
end

---@param revision integer? the revision my last announcement to everyone carried; nil makes the next login announce
function Identity.SetLastBroadcastRevision(revision)
    data().lastBroadcastRevision = revision
end

---@return integer? lastBroadcastRevision
function Identity.LastBroadcastRevision()
    return data().lastBroadcastRevision
end

---Whether the character is registered in the identity, linked or not.
---@param guid string
---@return boolean
function Identity.IsRegistered(guid)
    local character = data().chars[guid]
    return character ~= nil and character.linked ~= nil
end

---@param guid string
---@return boolean
function Identity.IsLinked(guid)
    local character = data().chars[guid]
    return character ~= nil and character.linked == true
end

---@param guid string
---@return WhosWho.Ruleset? ruleset nil for a character this account never logged in
function Identity.Ruleset(guid)
    local character = data().chars[guid]
    return character and character.ruleset
end

---Sets or clears the guild of one of this account's characters; does not change the record. The guild it joined keeps
---its join time.
---@param guid string
---@param clubId integer?
---@param name string? the guild's name; nil keeps the one last seen
function Identity.SetGuild(guid, clubId, name)
    local character = data().chars[guid]
    if not character then return end
    local guild = character.guild
    if not clubId then
        character.guild = nil
    elseif guild and (guild.id == nil or guild.id == clubId) then
        guild.id, guild.name = clubId, name or guild.name
    else
        character.guild = { id = clubId, name = name }
    end
end

---What the members of a guild enforcing linking get from me changed: a character of mine joined it, or the guild
---turned the rule on or off.
function Identity.GuildContentChanged()
    nextRevision()
end

---The club ID of the character's guild, as last seen.
---@param guid string
---@return integer?
function Identity.GuildId(guid)
    local character = data().chars[guid]
    return character and character.guild and character.guild.id
end

---Whether the character joined a guild whose club ID the game hasn't given yet.
---@param guid string
---@return boolean
function Identity.GuildIdPending(guid)
    local character = data().chars[guid]
    return character ~= nil and character.guild ~= nil and character.guild.id == nil
end

---PLAYER_GUILD_UPDATE: the character joined a guild.
---@param guid string
---@param clubId integer? nil when the game does not give it yet
function Identity.GuildJoined(guid, clubId)
    local character = data().chars[guid]
    if character then character.guild = { id = clubId, joinedAt = time() } end
end

---Whether the character joined its guild since its last login, /reloads included.
---@param guid string
---@return boolean
function Identity.JoinedGuildSinceLogin(guid)
    local character = data().chars[guid]
    local joinedAt = character and character.guild and character.guild.joinedAt
    return joinedAt ~= nil and character.loggedInAt ~= nil and joinedAt >= character.loggedInAt
end

---Whether one of this account's linked characters is in that guild.
---@param clubId integer
---@param ruleset WhosWho.Ruleset
---@return boolean
function Identity.HasLinkedCharacterInGuild(clubId, ruleset)
    for _, character in pairs(data().chars) do
        if character.linked and character.guild and character.guild.id == clubId and character.ruleset == ruleset then
            return true
        end
    end
    return false
end

---Whether one of this account's characters is in that guild.
---@param clubId integer
---@param ruleset WhosWho.Ruleset the ruleset of the character seen in that guild
---@return boolean
function Identity.HasCharacterInGuild(clubId, ruleset)
    for _, character in pairs(data().chars) do
        if character.guild and character.guild.id == clubId and character.ruleset == ruleset then return true end
    end
    return false
end

---The revision a character announces: the current one, while it is linked, or in a guild enforcing linking whose rule
---I opted in to.
---@param guid string
---@return integer? revision nil for a character that is not linked, unless its guild's rule adds it
function Identity.AnnouncedRevision(guid)
    local character = data().chars[guid]
    if not character then return nil end
    if character.linked then return data().rev end
    local clubId = character.guild and character.guild.id
    if clubId and ns.GuildSettings.EnforcesLinking(clubId) and Identity.EnforcedLinkingOptIn(clubId) == true then
        return data().rev
    end
    return nil
end

---Whether every character of mine in that guild is linked.
---@param clubId integer
---@param ruleset WhosWho.Ruleset
---@return boolean
function Identity.AllLinkedInGuild(clubId, ruleset)
    for _, character in pairs(data().chars) do
        if character.guild and character.guild.id == clubId and character.ruleset == ruleset and not character.linked then
            return false
        end
    end
    return true
end

---My answer to a guild enforcing linking: true opts in (my characters in it shared without linking), false refuses.
---@param clubId integer
---@return boolean? optIn nil while not answered
function Identity.EnforcedLinkingOptIn(clubId)
    local optIns = data().enforcedLinkingOptIns
    return optIns and optIns[clubId]
end

---Whether my identity is complete in a guild enforcing linking: I opted in, or all my characters in it are linked with
---my Guild scope on.
---@param clubId integer
---@param ruleset WhosWho.Ruleset
---@return boolean
function Identity.CompleteInGuild(clubId, ruleset)
    return Identity.EnforcedLinkingOptIn(clubId) == true
        or (ns.Scopes.Get("guild") and Identity.AllLinkedInGuild(clubId, ruleset))
end

---@type fun(clubId: integer)[]
local guildRuleKeptListeners = {}

---Adds a function called with a guild's club ID when a change would have stopped sharing with that guild, whose rule I
---had accepted: its members keep getting my characters in it.
---@param listener fun(clubId: integer)
function Identity.OnGuildRuleKept(listener)
    guildRuleKeptListeners[#guildRuleKeptListeners + 1] = listener
end

-- Before a change that would leave my identity incomplete in a guild enforcing linking (the Guild scope turned off, a
-- character unlinked): my identity complete there means I accepted its rule, which only leaving the guild undoes. It is
-- saved as accepted, so the guild keeps getting my characters in it. Only that guild (clubId), or all of them.
local function keepGuildRulesAccepted(clubId)
    local kept = {}
    for _, character in pairs(data().chars) do
        local guildId = character.guild and character.guild.id
        if guildId and (clubId == nil or guildId == clubId) and not kept[guildId]
            and ns.GuildSettings.EnforcesLinking(guildId) and Identity.EnforcedLinkingOptIn(guildId) ~= true
            and Identity.CompleteInGuild(guildId, character.ruleset) then
            kept[guildId] = true
        end
    end
    for guildId in pairs(kept) do
        Identity.SetEnforcedLinkingOptIn(guildId, true)
        for _, listener in ipairs(guildRuleKeptListeners) do listener(guildId) end
    end
end

---Before the Guild scope turns off: the guilds whose rule I accepted keep getting my characters in them.
function Identity.KeepGuildRulesAccepted()
    keepGuildRulesAccepted(nil)
end

---Saves my answer to a guild enforcing linking, or drops it (nil). Opting in or out changes what its members get.
---@param clubId integer
---@param optIn boolean?
function Identity.SetEnforcedLinkingOptIn(clubId, optIn)
    local identity = data()
    local wasOptedIn = Identity.EnforcedLinkingOptIn(clubId) == true
    identity.enforcedLinkingOptIns = identity.enforcedLinkingOptIns or {}
    identity.enforcedLinkingOptIns[clubId] = optIn
    if (optIn == true) ~= wasOptedIn then nextRevision() end
end

-- What I say in that guild, created when missing.
local function ownGuildEntry(clubId)
    local identity = data()
    identity.guilds = identity.guilds or {}
    identity.guilds[clubId] = identity.guilds[clubId] or {}
    return identity.guilds[clubId]
end

---Makes that character the one its guild shows me under.
---@param guid string
function Identity.SetGuildMain(guid)
    local character = data().chars[guid]
    local clubId = character and character.guild and character.guild.id
    if not clubId then return end
    local entry = ownGuildEntry(clubId)
    if entry.main == guid then return end
    entry.main, entry.mainAt = guid, GetServerTime()
    nextRevision()
end

---Sets my nickname in that guild; nil or an empty name goes back to my nickname.
---@param clubId integer
---@param nickname string?
---@return boolean ok
---@return WhosWho.NameErrorCode? err
function Identity.SetGuildNickname(clubId, nickname)
    local clean, err = ns.Record.CleanName(nickname)
    if err then return false, err end

    local entry = ownGuildEntry(clubId)
    if entry.nickname ~= clean then
        entry.nickname, entry.nicknameAt = clean, GetServerTime()
        nextRevision()
    end
    return true
end

---My nickname in that guild, nil when I set none.
---@param clubId integer
---@return string?
function Identity.GuildNickname(clubId)
    local entry = data().guilds and data().guilds[clubId]
    return entry and entry.nickname
end

---When the request of that kind from that guild I last answered was made; nil when I answered none.
---@param clubId integer
---@param kind string
---@return integer?
function Identity.AnsweredRequestAt(clubId, kind)
    local entry = data().guilds and data().guilds[clubId]
    return entry and entry.answered and entry.answered[kind]
end

---Remembers that I answered that guild's request of that kind, made at that time: it isn't asked again until a newer
---one. Changes no record.
---@param clubId integer
---@param kind string
---@param at integer
function Identity.AnswerRequest(clubId, kind, at)
    local entry = ownGuildEntry(clubId)
    entry.answered = entry.answered or {}
    entry.answered[kind] = at
end

---Whether that guild's members get a record of their own from me: the guild enforces linking, or I chose my main or my
---nickname in it.
---@param clubId integer
---@return boolean
function Identity.HasGuildContent(clubId)
    local entry = data().guilds and data().guilds[clubId]
    return ns.GuildSettings.EnforcesLinking(clubId) or (entry ~= nil and (entry.main ~= nil or entry.nickname ~= nil))
end

---Whether the character was unlinked after being linked: it declares no identity (NOID).
---@param guid string
---@return boolean
function Identity.IsRemoved(guid)
    local character = data().chars[guid]
    return character ~= nil and character.removedAt ~= nil
end

---@return integer
function Identity.LinkedCount()
    local count = 0
    for _, character in pairs(data().chars) do
        if character.linked then count = count + 1 end
    end
    return count
end

---Every character of this account, registered or not.
---@return table<string, WhosWho.OwnCharacter> characters by GUID
function Identity.Characters()
    return data().chars
end

---This account's linked characters, the main first, then by name.
---@return WhosWho.OwnCharacter[]
function Identity.LinkedCharacters()
    local identity = data()
    local characters = { identity.chars[identity.main] }

    local others = {}
    for guid, character in pairs(identity.chars) do
        if character.linked and guid ~= identity.main then others[#others + 1] = character end
    end
    table.sort(others, function(a, b) return a.name < b.name end)
    for _, character in ipairs(others) do characters[#characters + 1] = character end

    return characters
end

local function findFirstLinked(identity)
    local first
    for guid, character in pairs(identity.chars) do
        if character.linked and (not first or guid < first) then first = guid end
    end
    return first
end

local function setMain(identity, guid)
    if identity.main == guid then return end
    identity.main, identity.mainAt = guid, GetServerTime()
end

local function setNickname(identity, nickname)
    if identity.nickname == nickname then return end
    identity.nickname, identity.nicknameAt = nickname, GetServerTime()
end

local function setLinked(guid, linked)
    local identity = data()
    local character = identity.chars[guid]
    if not character then return end

    local wasLinked = character.linked == true
    character.linked = linked
    if wasLinked == linked then return end

    if linked and not identity.main then setMain(identity, guid) end
    if not linked and identity.main == guid then setMain(identity, findFirstLinked(identity)) end
    if linked then character.linkedAt = GetServerTime() end
    character.removedAt = not linked and GetServerTime() or nil
    nextRevision()
end

---Adds one of this account's characters to the identity. The first one linked becomes the main.
---@param guid string
function Identity.Link(guid)
    setLinked(guid, true)
end

---Removes one of this account's characters from the identity. Unlinking the main makes another linked
---character the main.
---@param guid string
function Identity.Unlink(guid)
    local clubId = Identity.GuildId(guid)
    if clubId then keepGuildRulesAccepted(clubId) end
    setLinked(guid, false)
end

---Unlinks every character and removes the nickname, in one revision: each unlinked character declares no identity, and
---players forget the identity once its last character did. Every character becomes unregistered, so each one is asked
---again at its next login.
function Identity.Forget()
    keepGuildRulesAccepted(nil)
    local identity = data()
    local unlinked = {}
    for _, character in pairs(identity.chars) do
        if character.linked then unlinked[#unlinked + 1] = character end
        character.linked = nil
    end
    if not unlinked[1] and not identity.nickname and not identity.accounts and not identity.partOf then return end

    local linkedAccounts = ns.LinkedAccounts.List()
    setMain(identity, nil)
    setNickname(identity, nil)
    identity.accounts, identity.partOf = nil, nil
    -- Each account is released while the character its link code named is still known: it is told after.
    for _, account in ipairs(linkedAccounts) do ns.LinkedAccounts.Release(account.id) end
    identity.accountCharacters, identity.mainIdentityNickname = nil, nil
    for _, character in ipairs(unlinked) do character.removedAt = GetServerTime() end
    nextRevision()
end

-- Other accounts -----------------------------------------------------------------------------------

---@alias WhosWho.AccountErrorCode "invalid"|"own"|"role"|"full"

-- Why an ID can't be another of my accounts: not an identity ID, or my own.
local function otherIdentityError(id)
    if not ns.Record.IsId(id) then return "invalid" end
    if id == data().id then return "own" end
    return nil
end

local function setAccountCharacter(id, name)
    local identity = data()
    local characters = identity.accountCharacters or {}
    characters[id] = name
    identity.accountCharacters = next(characters) and characters or nil
end

---My other accounts, when this account is my main identity.
---@return table<string, true>? accounts by identity ID
function Identity.Accounts()
    return data().accounts
end

---@return string? id my main identity's ID, when this account is part of it
function Identity.PartOf()
    return data().partOf
end

---Declares another of my accounts, from my main identity.
---@param id string its identity ID
---@return boolean ok
---@return WhosWho.AccountErrorCode? err when refused
function Identity.AddAccount(id)
    local identity = data()
    local err = otherIdentityError(id)
    if err then return false, err end
    if identity.partOf then return false, "role" end

    local accounts = identity.accounts or {}
    if accounts[id] then return true end
    local count = 0
    for _ in pairs(accounts) do count = count + 1 end
    if count >= ns.Record.MAX_ACCOUNTS then return false, "full" end

    accounts[id] = true
    identity.accounts = accounts
    ns.LinkedAccounts.Hold(id)
    nextRevision()
    return true
end

---Removes one of my other accounts from my main identity.
---@param id string its identity ID
function Identity.RemoveAccount(id)
    local identity = data()
    local accounts = identity.accounts
    if not accounts then return end
    if not accounts[id] then return end

    accounts[id] = nil
    if next(accounts) == nil then identity.accounts = nil end
    ns.LinkedAccounts.Release(id)
    setAccountCharacter(id, nil)
    nextRevision()
end

---Declares this account part of my main identity, or no longer (nil).
---@param id string? my main identity's ID
---@return boolean ok
---@return WhosWho.AccountErrorCode? err when refused
function Identity.SetPartOf(id)
    local identity = data()
    if id ~= nil then
        local err = otherIdentityError(id)
        if err then return false, err end
        if identity.accounts then return false, "role" end
    end

    if identity.partOf ~= id then
        local previous = identity.partOf
        identity.partOf = id
        if previous then
            ns.LinkedAccounts.Release(previous)
            setAccountCharacter(previous, nil)
        end
        if id then ns.LinkedAccounts.Hold(id) end
        identity.mainIdentityNickname = id and ns.LinkedAccounts.Nickname(id) or nil
        nextRevision()
    end
    return true
end

---The code another of my accounts pastes to link to this one: my identity's ID, and the character I play, for the two
---accounts to reach each other, without a space: "<id>-First-Surname".
---@param name string the character's whole name
---@return string
function Identity.LinkCode(name)
    return data().id .. "-" .. name:gsub(" ", "-")
end

---Links to the account of a link code: as my main identity, or as another of my accounts. Pasting a newer code of a
---linked account only replaces its character.
---@param code string
---@param partOf boolean whether the code's account is my main identity
---@return boolean ok
---@return WhosWho.AccountErrorCode? err when refused
function Identity.LinkWithCode(code, partOf)
    local id, name = code:gsub("%s+", ""):match("^(%x+)%-(.+)$")
    if not id then return false, "invalid" end
    name = name:gsub("%-", " ")
    if not ns.Record.IsName(name) then return false, "invalid" end

    local ok, err
    if partOf then
        ok, err = Identity.SetPartOf(id)
    else
        ok, err = Identity.AddAccount(id)
    end
    if not ok then return false, err end

    setAccountCharacter(id, name)
    return true
end

---A record of my main identity arrived: the name it goes by now stands for my nickname, in my record too.
---@param nickname string?
function Identity.SetMainIdentityNickname(nickname)
    local identity = data()
    if not nickname or identity.mainIdentityNickname == nickname then return end
    identity.mainIdentityNickname = nickname
    nextRevision()
end

---Whether that identity is one of my linked accounts: one I declared.
---@param id string
---@return boolean
function Identity.IsLinkedAccount(id)
    local identity = data()
    return identity.partOf == id or (identity.accounts ~= nil and identity.accounts[id] == true)
end

---The character each linked account's link code named.
---@return table<string, string>? by identity ID
function Identity.AccountCharacters()
    return data().accountCharacters
end

-- Other computers --------------------------------------------------------------------------------

local function copyTable(t)
    local out = {}
    for k, v in pairs(t) do out[k] = type(v) == "table" and copyTable(v) or v end
    return out
end

---This account's identity as another computer takes it (Identity.Import): everything saved but the signatures, made
---again there, and the last logout and the revision last announced, which are this computer's.
---@return WhosWho.IdentityData
function Identity.Transfer()
    local transfer = copyTable(data())
    transfer.signatures, transfer.lastLogout, transfer.lastBroadcastRevision = nil, nil, nil
    return transfer
end

local function isOptional(value, valueType)
    return value == nil or type(value) == valueType
end

local function isOwnCharacter(guid, character)
    return ns.Record.IsGuid(guid) and ns.Record.IsCharacter(character)
        and isOptional(character.linked, "boolean") and isOptional(character.level, "number")
        and isOptional(character.lastSeen, "number") and isOptional(character.removedAt, "number")
        and isOptional(character.loggedInAt, "number") and isOptional(character.guild, "table")
end

local function isAccountList(accounts)
    if type(accounts) ~= "table" then return false end
    for id, listed in pairs(accounts) do
        if listed ~= true or not ns.Record.IsId(id) then return false end
    end
    return true
end

-- Whether a value is an identity another computer gave (Identity.Transfer): its key pair, and the fields this computer
-- reads.
local function isTransfer(transfer)
    if type(transfer) ~= "table" then return false end
    if not (ns.Record.IsId(transfer.seed) and ns.Record.IsId(transfer.id)) then return false end
    if not (ns.Record.IsPositiveInteger(transfer.rev) and type(transfer.chars) == "table") then return false end
    for guid, character in pairs(transfer.chars) do
        if not isOwnCharacter(guid, character) then return false end
    end
    local main = transfer.main and transfer.chars[transfer.main]
    if transfer.main ~= nil and not (main and main.linked) then return false end
    if transfer.nickname ~= nil and not ns.Record.IsName(transfer.nickname) then return false end
    if not (isOptional(transfer.nicknameAt, "number") and isOptional(transfer.mainAt, "number")
        and isOptional(transfer.basedOn, "number")) then
        return false
    end
    if transfer.mainIdentityNickname ~= nil and not ns.Record.IsName(transfer.mainIdentityNickname) then return false end
    if transfer.partOf ~= nil and not ns.Record.IsId(transfer.partOf) then return false end
    if transfer.accounts ~= nil and not isAccountList(transfer.accounts) then return false end
    if not (isOptional(transfer.accountCharacters, "table") and isOptional(transfer.enforcedLinkingOptIns, "table")
        and isOptional(transfer.guilds, "table")) then
        return false
    end

    return transfer.id == Crypto.ToHex(Crypto.Ed25519.PublicKey(Crypto.FromHex(transfer.seed)))
end

-- The identity IDs of the accounts an identity is linked to: its other accounts, or its main identity.
local function linkedAccountIds(identity)
    local ids = {}
    for id in pairs(identity.accounts or {}) do ids[id] = true end
    if identity.partOf then ids[identity.partOf] = true end
    return ids
end

---Takes this account's identity from another computer (Identity.Transfer) in place of this computer's, which other
---players forget once its characters announced the one taken. Of each character, the entry last played is kept, with
---the other computer's link, unlink or "not this character"; one only this computer linked stays linked, in a new
---revision. The last logout stays this computer's, and the next login announces.
---@param transfer any
---@return boolean ok false when it isn't an identity another computer gave
function Identity.Import(transfer)
    if not isTransfer(transfer) then return false end

    local identity = data()
    local linkedHere = false
    for guid, character in pairs(identity.chars) do
        local imported = transfer.chars[guid]
        local registration = imported and imported.linked ~= nil and imported or character
        if registration == character and character.linked then linkedHere = true end
        local kept = (not imported or (character.lastSeen or 0) > (imported.lastSeen or 0)) and character or imported
        kept.linked, kept.linkedAt, kept.removedAt = registration.linked, registration.linkedAt, registration.removedAt
        transfer.chars[guid] = kept
    end
    if not transfer.main then setMain(transfer, findFirstLinked(transfer)) end
    transfer.basedOn = transfer.rev

    -- A link this computer's identity has and the one taken doesn't: released while its link code's character is known.
    local accountsBefore, accountsAfter = linkedAccountIds(identity), linkedAccountIds(transfer)
    for id in pairs(accountsBefore) do
        if not accountsAfter[id] then ns.LinkedAccounts.Release(id) end
    end
    transfer.signatures, transfer.lastLogout, transfer.lastBroadcastRevision = nil, identity.lastLogout, nil
    ns.data.identity = transfer
    for id in pairs(accountsAfter) do
        if not accountsBefore[id] then ns.LinkedAccounts.Hold(id) end
    end
    -- The person this computer knew under the identity taken is me.
    ns.People.Forget(transfer.id)

    if linkedHere then
        nextRevision()
    else
        revisionChanged()
    end
    return true
end

---What a record of my other computer changed here (Identity.MergeOtherComputer).
---@class WhosWho.OtherComputerChanges
---@field linked string[] the names of the characters it linked here, sorted
---@field unlinked string[] the names of the characters it unlinked here, sorted
---@field values integer the nickname, the main and the guild entries' values it set here

---@type fun(changes: WhosWho.OtherComputerChanges)[]
local mergeListeners = {}

---Adds a function called after each record of my other computer merged.
---@param listener fun(changes: WhosWho.OtherComputerChanges)
function Identity.OnOtherComputerMerged(listener)
    mergeListeners[#mergeListeners + 1] = listener
end

-- A character linked there is linked here, unless it was unlinked here since; one unknown here is added. Whether it
-- was linked here.
local function mergeCharacter(identity, guid, theirs)
    -- Added by a guild's rule, not linked.
    if not theirs.linkedAt then return false end

    local mine = identity.chars[guid]
    if not mine then
        mine = {
            name = theirs.name, ruleset = theirs.ruleset, classID = theirs.classID, raceID = theirs.raceID,
            maxLevelAt = theirs.maxLevelAt,
        }
        identity.chars[guid] = mine
    end
    if mine.linked then return false end
    if theirs.linkedAt <= (mine.removedAt or 0) then return false end

    mine.linked, mine.linkedAt, mine.removedAt = true, theirs.linkedAt, nil
    return true
end

-- The main is always a linked character: the first one when it isn't.
local function keepMainLinked(identity)
    local main = identity.main and identity.chars[identity.main]
    if main and main.linked then return end
    setMain(identity, findFirstLinked(identity))
end

---Takes a verified record of mine my other computer made (Identity.IsOtherComputer): of each item, the one changed
---last wins. A character linked there is linked here unless unlinked here since; one linked here that the record's
---general part leaves out is unlinked when it was linked by the time of my revision that record includes (basedOn).
---The nickname, the main and each guild entry's values go by their times. Then a new revision, later than the
---record's, which this identity now includes.
---@param record WhosWho.SignedIdentityRecord
---@return WhosWho.OtherComputerChanges
function Identity.MergeOtherComputer(record)
    local identity = data()
    local changes = { linked = {}, unlinked = {}, values = 0 }
    -- The general part: a main, or the time the last one went (Forget me).
    local general = record.main ~= nil or record.mainAt ~= nil

    local listed = 0
    for guid, theirs in pairs(record.chars) do
        listed = listed + 1
        if mergeCharacter(identity, guid, theirs) then changes.linked[#changes.linked + 1] = theirs.name end
    end
    -- A record holding the most characters it may leaves linked ones out.
    if general and listed < ns.Record.MAX_CHARACTERS then
        for guid, mine in pairs(identity.chars) do
            if mine.linked and not record.chars[guid] and (mine.linkedAt or 0) <= (record.basedOn or 0) then
                mine.linked, mine.removedAt = false, GetServerTime()
                changes.unlinked[#changes.unlinked + 1] = mine.name
            end
        end
    end
    table.sort(changes.linked)
    table.sort(changes.unlinked)

    -- On another of my accounts, the record's nickname is my main identity's.
    if general and not record.partOf and (record.nicknameAt or 0) > (identity.nicknameAt or 0) then
        identity.nickname, identity.nicknameAt = record.nickname, record.nicknameAt
        changes.values = changes.values + 1
    end
    if general and (record.mainAt or 0) > (identity.mainAt or 0) then
        identity.main, identity.mainAt = record.main, record.mainAt
        changes.values = changes.values + 1
    end
    keepMainLinked(identity)

    local theirs = record.guild
    local entry = theirs.id and identity.guilds and identity.guilds[theirs.id] or {}
    if theirs.id and (theirs.mainAt or 0) > (entry.mainAt or 0) then
        entry = ownGuildEntry(theirs.id)
        -- Left out of the entry when it is the record's main.
        entry.main, entry.mainAt = theirs.main or record.main, theirs.mainAt
        changes.values = changes.values + 1
    end
    if theirs.id and (theirs.nicknameAt or 0) > (entry.nicknameAt or 0) then
        entry = ownGuildEntry(theirs.id)
        entry.nickname, entry.nicknameAt = theirs.nickname, theirs.nicknameAt
        changes.values = changes.values + 1
    end

    identity.rev, identity.basedOn = math.max(identity.rev, record.rev), record.rev
    nextRevision()
    for _, listener in ipairs(mergeListeners) do listener(changes) end
    return changes
end

-- Main and nickname ------------------------------------------------------------------------------

---@return string? guid nil while no character is linked
---@return WhosWho.OwnCharacter? character
function Identity.Main()
    local identity = data()
    return identity.main, identity.chars[identity.main]
end

---@param guid string a linked character
---@return boolean ok false when the character is not linked
function Identity.SetMain(guid)
    if not Identity.IsLinked(guid) then return false end

    local identity = data()
    if identity.main ~= guid then
        setMain(identity, guid)
        nextRevision()
    end
    return true
end

-- On another of my accounts, what my main identity goes by; my own nickname comes back when the link ends.
local function shownNickname(identity)
    return identity.mainIdentityNickname or identity.nickname
end

---Whether the identity has a nickname override; without one, it goes by its main character's name.
---@return boolean
function Identity.HasNickname()
    return shownNickname(data()) ~= nil
end

---The nickname override, or the main character's name.
---@return string? nickname nil while no character is linked
function Identity.Nickname()
    local _, main = Identity.Main()
    if not main then return nil end

    return shownNickname(data()) or main.name
end

---@param nickname string? nil removes the override: the main character's name is shown
---@return boolean ok
---@return WhosWho.NameErrorCode? err when refused
function Identity.SetNickname(nickname)
    local clean, err = ns.Record.CleanName(nickname)
    if err then return false, err end

    local identity = data()
    if identity.nickname ~= clean then
        setNickname(identity, clean)
        nextRevision()
    end
    return true
end

-- Record -----------------------------------------------------------------------------------------

-- This computer's tag in my records, drawn the first time: whether two records of mine were made by one computer.
local function computerTag()
    ns.data.computer = ns.data.computer or ("%04x"):format(fastrandom(0, 0xffff))
    return ns.data.computer
end

---@return integer
function Identity.Revision()
    return data().rev
end

---Whether a revision of mine may hold changes of my other computer not taken here: later than the one this identity
---includes, and not the current one.
---@param rev integer
---@return boolean
function Identity.IsUnmerged(rev)
    local identity = data()
    return rev > (identity.basedOn or 0) and rev ~= identity.rev
end

---Whether a record of mine was made by another computer than this one; one made before the computer tags can't tell.
---@param signedRecord WhosWho.SignedIdentityRecord
---@return boolean
function Identity.IsOtherComputer(signedRecord)
    return signedRecord.computer ~= nil and signedRecord.computer ~= computerTag()
end

---Adds a function called after each change of revision.
---@param listener fun()
function Identity.OnRevisionChanged(listener)
    revisionListeners[#revisionListeners + 1] = listener
end

---My characters in that guild, the one I chose as its guild main first, then the linked ones, then by name: the first one
---stands for me there when I chose it, or when my main is not in it.
---@param clubId integer
---@param ruleset WhosWho.Ruleset?
---@return string[] guids
function Identity.CharactersInGuild(clubId, ruleset)
    local characters = data().chars
    local chosen = data().guilds and data().guilds[clubId] and data().guilds[clubId].main
    local guids = {}
    for guid, character in pairs(characters) do
        if character.guild and character.guild.id == clubId and character.ruleset == ruleset then
            guids[#guids + 1] = guid
        end
    end
    table.sort(guids, function(a, b)
        local aChosen, bChosen = a == chosen, b == chosen
        if aChosen ~= bChosen then return aChosen end
        local aLinked, bLinked = characters[a].linked == true, characters[b].linked == true
        if aLinked ~= bLinked then return aLinked end
        if characters[a].name ~= characters[b].name then return characters[a].name < characters[b].name end
        return a < b
    end)
    return guids
end

---The unsigned record of the current revision. Its general part: my linked characters, my nickname, my main and my other
---accounts or the main identity this one is part of. For the
---members of a guild whose members get a record of their own (Identity.HasGuildContent), that guild's entry: when it
---enforces linking, my characters in that guild too, listed as forced when the record has no general part or they
---aren't linked; the guild main I chose there, otherwise my main when it is in the guild, otherwise, when the guild
---enforces linking or the record has no general part, the first of my characters in it; my nickname there. Past
---Record.MAX_CHARACTERS, the main, the guild main and the lowest GUIDs are kept.
---@param general boolean whether the record holds the general part
---@param clubId integer? the guild whose members get the record; nil for no guild's entry
---@param ruleset WhosWho.Ruleset? that guild's ruleset
---@return WhosWho.IdentityRecord
function Identity.UnsignedRecord(general, clubId, ruleset)
    local identity = data()
    ---@type table<string, boolean> by GUID: the characters in the record, true for the ones that guild's rule adds
    local included = {}
    if general then
        for guid, character in pairs(identity.chars) do
            if character.linked then included[guid] = false end
        end
    end
    local main = general and identity.main or nil
    local guildMain
    local entry = clubId and identity.guilds and identity.guilds[clubId] or {}
    if clubId then
        local enforced = ns.GuildSettings.EnforcesLinking(clubId)
        local inGuild, mainInGuild = {}, false
        for _, guid in ipairs(Identity.CharactersInGuild(clubId, ruleset)) do
            if enforced and included[guid] == nil then included[guid] = true end
            if included[guid] ~= nil then
                inGuild[#inGuild + 1] = guid
                if guid == identity.main then mainInGuild = true end
            end
        end
        local chosen = inGuild[1] ~= nil and inGuild[1] == entry.main and inGuild[1] or nil
        guildMain = chosen or mainInGuild and identity.main or (enforced or not general) and inGuild[1] or nil
        if guildMain == main then guildMain = nil end
    end

    local others = {}
    for guid in pairs(included) do
        if guid ~= main and guid ~= guildMain then others[#others + 1] = guid end
    end
    table.sort(others)
    local guids = {}
    if main then guids[#guids + 1] = main end
    if guildMain then guids[#guids + 1] = guildMain end
    for i = 1, math.min(#others, ns.Record.MAX_CHARACTERS - #guids) do guids[#guids + 1] = others[i] end

    local chars, forced = {}, nil
    for _, guid in ipairs(guids) do
        local character = identity.chars[guid]
        chars[guid] = {
            name = character.name, ruleset = character.ruleset, classID = character.classID, raceID = character.raceID,
            maxLevelAt = character.maxLevelAt, linkedAt = character.linked and character.linkedAt or nil,
        }
        if included[guid] then
            forced = forced or {}
            forced[guid] = true
        end
    end
    -- The guild's entry only when it says something: otherwise its members get everyone's record.
    local guild = { consent = ns.Scopes.Get("guild") }
    if clubId and (guildMain or forced or entry.nickname) then
        guild.id, guild.main, guild.nickname, guild.forced = clubId, guildMain, entry.nickname, forced
        guild.mainAt, guild.nicknameAt = entry.mainAt, entry.nicknameAt
    end

    local accounts
    if general and identity.accounts then
        accounts = {}
        for id in pairs(identity.accounts) do accounts[id] = true end
    end
    return {
        v = ns.Record.VERSION, id = identity.id, rev = identity.rev, nickname = general and shownNickname(identity) or nil,
        main = main, chars = chars, guild = guild, accounts = accounts, partOf = general and identity.partOf or nil,
        nicknameAt = general and identity.nicknameAt or nil, mainAt = general and identity.mainAt or nil,
        basedOn = identity.basedOn, computer = computerTag(),
    }
end

---The signed bytes of my record without its revision: equal while it says the same.
---@param general boolean
---@param clubId integer?
---@param ruleset WhosWho.Ruleset?
---@return string
function Identity.RecordBytesWithoutRevision(general, clubId, ruleset)
    return ns.Record.CanonicalWithoutRevision(Identity.UnsignedRecord(general, clubId, ruleset))
end

---Signing takes about 120 ms in game, so each record's signature is kept while it covers the same bytes.
---@param general boolean
---@param clubId integer?
---@param ruleset WhosWho.Ruleset?
---@return WhosWho.SignedIdentityRecord
function Identity.SignedRecord(general, clubId, ruleset)
    local identity = data()
    local record = Identity.UnsignedRecord(general, clubId, ruleset)
    ---@cast record WhosWho.SignedIdentityRecord
    local digest = ns.Crypto.ToHex(ns.Crypto.SHA512(ns.Record.Canonical(record)))
    local signatures = identity.signatures or {}
    identity.signatures = signatures
    if signatures[digest] then
        record.sig = signatures[digest]
        return record
    end

    ns.Record.Sign(record, identity.seed)
    signatures[digest] = record.sig
    return record
end

---Signs bytes with my identity's key (about 120 ms in game).
---@param bytes string
---@return string sig 128 hex characters
function Identity.Sign(bytes)
    local identity = data()
    return ns.Crypto.ToHex(ns.Crypto.Ed25519.Sign(bytes, ns.Crypto.FromHex(identity.seed), ns.Crypto.FromHex(identity.id)))
end

---The Guild scope changed: it is the record's guild consent, so the record gets a new revision.
function Identity.GuildScopeChanged()
    nextRevision()
end
