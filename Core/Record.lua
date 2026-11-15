local _, ns = ...
---@cast ns WhosWho.Namespace
local Crypto = ns.Crypto

---@class WhosWho.Record
local Record = {}
ns.Record = Record

-- Format -----------------------------------------------------------------------------------------

-- Raised only for a field the versions before it must not ignore: they refuse the record. Version 1, up to 0.2.0, was
-- signed over a fixed list of fields.
Record.VERSION = 2
Record.MAX_CHARACTERS = 50
Record.MAX_ACCOUNTS = 8
-- Larger numbers would lose digits once written into the signed bytes.
Record.MAX_REVISION = 2 ^ 31 - 1

---A self-declared identity, as stored and exchanged.
---@class WhosWho.IdentityRecord
---@field v integer format version
---@field id string public key, 64 hex characters
---@field rev integer
---@field nickname string? override of the main character's name
---@field main string? GUID of the main character, one of chars; nil without characters, or when a guild main stands in
---@field chars table<string, WhosWho.Character> by GUID
---@field guild WhosWho.GuildSharing
---@field accounts table<string, true>? by identity ID: the owner's other accounts, when this is their main identity
---@field partOf string? the ID of the owner's main identity, when this is another of their accounts
---@field nicknameAt integer? server time when the owner last set or removed the nickname; with the general part
---@field mainAt integer? server time when the main last changed; with the general part
---@field basedOn integer? the revision of the owner's other computer's record this one includes: the last one merged
---@field computer string? the tag of the owner's computer that made the record, 4 hex characters

---What the owner allows within the guilds of their characters, and, in the record sent to a guild's members, that guild's
---entry: what the owner says there.
---@class WhosWho.GuildSharing
---@field consent boolean the record may be passed on to the members of those guilds: the owner's Guild scope
---@field id integer? the club ID of the guild the record was sent to; nil in everyone's record, and the fields below too
---@field main string? GUID of the character that guild shows the identity under, one of chars; nil: the record's main
---@field nickname string? the identity's nickname in that guild; nil: the record's nickname
---@field forced table<string, true>? by GUID: the characters in that guild its rule adds, also in chars
---@field mainAt integer? server time when the owner last chose the character that guild shows them under
---@field nicknameAt integer? server time when the owner last set or removed their nickname in that guild

---An identity record with its signature.
---@class WhosWho.SignedIdentityRecord: WhosWho.IdentityRecord
---@field sig string signature, 128 hex characters

---@enum WhosWho.Ruleset
Record.RULESET = { Normal = 1, PvP = 2, RP = 3, Hardcore = 4 }

---What a record says about one character.
---@class WhosWho.Character
---@field name string "First Surname"
---@field ruleset WhosWho.Ruleset
---@field classID integer the game's class ID, as UnitClass returns it
---@field raceID integer? the game's race ID, as UnitRace returns it; absent from older records
---@field maxLevelAt number? seconds, from time(): when it reached the highest level, absent when not known
---@field linkedAt integer? server time when it was last linked; absent when not linked or linked before it was kept

-- Names ------------------------------------------------------------------------------------------

Record.MIN_NAME_LENGTH = 2
Record.MAX_NAME_LENGTH = 25

-- Control characters would corrupt saved data and records; "|" starts WoW escape sequences (colors, links).
Record.FORBIDDEN = "[%c|]"

---@alias WhosWho.NameErrorCode "short"|"long"|"invalid"

local function collapseSpaces(s)
    s = s:gsub("%s+", " ")
    return s:match("^ ?(.-) ?$")
end

---A name as it may appear in shared data: spaces trimmed and collapsed, no forbidden character, length checked.
---@param name string? nil stays nil: no name
---@return string? clean
---@return WhosWho.NameErrorCode? err when refused
function Record.CleanName(name)
    if name == nil then return nil end

    name = collapseSpaces(name)
    if name:find(Record.FORBIDDEN) then return nil, "invalid" end

    local length = strlenutf8(name)
    if length < Record.MIN_NAME_LENGTH then return nil, "short" end
    if length > Record.MAX_NAME_LENGTH then return nil, "long" end

    return name
end

-- Validation -------------------------------------------------------------------------------------

local function isHex(s, length)
    return type(s) == "string" and #s == length and not s:find("[^0-9a-f]")
end

---An identity ID: a public key, 64 lowercase hex characters.
---@param s any
---@return boolean
function Record.IsId(s)
    return isHex(s, 64)
end

---A signature: 128 lowercase hex characters.
---@param s any
---@return boolean
function Record.IsSignature(s)
    return isHex(s, 128)
end

---@param s any
---@return boolean
function Record.IsGuid(s)
    return type(s) == "string" and s:find("^Player%-%d+%-%x+$") ~= nil
end

---A name as a record holds it: already clean (Record.CleanName).
---@param s any
---@return boolean
function Record.IsName(s)
    return type(s) == "string" and Record.CleanName(s) == s
end

---An integer from 1 to Record.MAX_REVISION, the largest the signed bytes write exactly: a revision, a club ID.
---@param n any
---@return boolean
function Record.IsPositiveInteger(n)
    return type(n) == "number" and n >= 1 and n <= Record.MAX_REVISION and n % 1 == 0
end

---@param n any
---@return boolean
function Record.IsRuleset(n)
    for _, ruleset in pairs(Record.RULESET) do
        if n == ruleset then return true end
    end
    return false
end

---A class the game knows.
---@param n any
---@return boolean
function Record.IsClassID(n)
    return Record.IsPositiveInteger(n) and C_CreatureInfo.GetClassInfo(n) ~= nil
end

-- Absent, or a positive integer.
local function isOptionalPositiveInteger(n)
    return n == nil or Record.IsPositiveInteger(n)
end

---A character as a record lists it: name, ruleset and class; race, when it reached the highest level and when it was
---linked optional.
---@param character any
---@return boolean
function Record.IsCharacter(character)
    return type(character) == "table"
        and Record.IsName(character.name)
        and Record.IsRuleset(character.ruleset)
        and Record.IsClassID(character.classID)
        and isOptionalPositiveInteger(character.raceID)
        and isOptionalPositiveInteger(character.maxLevelAt)
        and isOptionalPositiveInteger(character.linkedAt)
end

-- The record's guild part: the consent, and, sent to a guild's members, that guild's entry, its characters among chars.
local function isGuildSharing(guild, chars)
    if type(guild) ~= "table" or type(guild.consent) ~= "boolean" then return false end
    if guild.id == nil then
        return guild.main == nil and guild.nickname == nil and guild.forced == nil and guild.mainAt == nil
            and guild.nicknameAt == nil
    end
    if not Record.IsPositiveInteger(guild.id) then return false end
    if not (isOptionalPositiveInteger(guild.mainAt) and isOptionalPositiveInteger(guild.nicknameAt)) then return false end
    if guild.main ~= nil and not chars[guild.main] then return false end
    if guild.nickname ~= nil and not Record.IsName(guild.nickname) then return false end
    if guild.forced ~= nil then
        if type(guild.forced) ~= "table" or next(guild.forced) == nil then return false end
        for guid, forced in pairs(guild.forced) do
            if forced ~= true or not chars[guid] then return false end
        end
    end

    return true
end

-- An identity ID other than the record's own.
local function isOtherIdentity(s, id)
    return Record.IsId(s) and s ~= id
end

-- The main identity's other accounts: from one to Record.MAX_ACCOUNTS.
local function isAccountList(accounts, id)
    if type(accounts) ~= "table" or next(accounts) == nil then return false end

    local count = 0
    for account, listed in pairs(accounts) do
        if listed ~= true or not isOtherIdentity(account, id) then return false end
        count = count + 1
    end
    return count <= Record.MAX_ACCOUNTS
end

---Checks the structure only: the fields this version knows, and the limits of the signed bytes; fields a later version
---adds are kept. The signature is checked by Record.Verify.
---@param record any
---@return boolean ok
---@return string? err the first check that failed
function Record.Validate(record)
    if type(record) ~= "table" then return false, "not a table" end
    if record.v ~= Record.VERSION then return false, "version" end
    if not Record.IsId(record.id) then return false, "id" end
    if not Record.IsPositiveInteger(record.rev) then return false, "rev" end
    if record.nickname ~= nil and not Record.IsName(record.nickname) then return false, "nickname" end
    if record.sig ~= nil and not Record.IsSignature(record.sig) then return false, "sig" end
    if type(record.chars) ~= "table" then return false, "chars" end

    local count = 0
    for guid, character in pairs(record.chars) do
        if not Record.IsGuid(guid) then return false, "guid" end
        if not Record.IsCharacter(character) then return false, "character" end
        count = count + 1
    end
    if count > Record.MAX_CHARACTERS then return false, "chars" end
    if not isGuildSharing(record.guild, record.chars) then return false, "guild" end
    if record.accounts ~= nil and not isAccountList(record.accounts, record.id) then return false, "accounts" end
    if record.partOf ~= nil and not isOtherIdentity(record.partOf, record.id) then return false, "partOf" end
    if record.accounts ~= nil and record.partOf ~= nil then return false, "partOf" end
    if not (isOptionalPositiveInteger(record.nicknameAt) and isOptionalPositiveInteger(record.mainAt)) then
        return false, "times"
    end
    if not isOptionalPositiveInteger(record.basedOn) then return false, "basedOn" end
    if record.computer ~= nil and not isHex(record.computer, 4) then return false, "computer" end

    if count == 0 then
        if record.main ~= nil then return false, "main" end
    elseif record.main == nil then
        -- The record of a guild's members without my main: its guild main stands for it.
        if record.guild.main == nil then return false, "main" end
    elseif not record.chars[record.main] then
        return false, "main"
    end

    if not Record.Canonical(record) then return false, "limits" end
    return true
end

---Whether the record holds a guild's entry: it was sent to that guild's members.
---@param record WhosWho.IdentityRecord
---@return boolean
function Record.HasGuildEntry(record)
    return record.guild.id ~= nil
end

---The character the record shows the identity under in that guild: the guild main of its entry for that guild,
---otherwise its main; a record without one, its guild main.
---@param record WhosWho.IdentityRecord
---@param clubId integer? my current character's guild
---@return string? guid
function Record.ShownMain(record, clubId)
    local guild = record.guild
    if guild.main and (guild.id == clubId or not record.main) then return guild.main end
    return record.main
end

---The nickname the record shows the identity under in that guild: the nickname of its entry for that guild, otherwise
---its nickname.
---@param record WhosWho.IdentityRecord
---@param clubId integer? my current character's guild
---@return string? nickname nil: the shown main's name
function Record.ShownNickname(record, clubId)
    local guild = record.guild
    if guild.nickname and guild.id == clubId then return guild.nickname end
    return record.nickname
end

-- Signature --------------------------------------------------------------------------------------

-- Limits of the signed bytes, checked while they are built, so that hashing them stays short (about 4.6 ms per KB in
-- game): each one at least twice what the largest legitimate record needs (Tests/Model-Test.lua builds it). A limit
-- raised later is refused by every older client.
Record.MAX_SIGNED_LENGTH = 32768
local MAX_KEYS = 1024
local MAX_DEPTH = 6
local MAX_STRING_LENGTH = 4096

-- Appends the value's bytes: strings with their length, integers, booleans, and tables with their entries sorted by
-- key bytes. False once a limit is passed or another kind of value is met.
---@param value any
---@param out { parts: string[], length: integer, keys: integer }
---@param depth integer
---@return boolean
local function encode(value, out, depth)
    local bytes
    local kind = type(value)
    if kind == "string" then
        if #value > MAX_STRING_LENGTH then return false end
        bytes = "s" .. #value .. ":" .. value
    elseif kind == "number" then
        if value % 1 ~= 0 or math.abs(value) > Record.MAX_REVISION then return false end
        bytes = ("i%d;"):format(value)
    elseif kind == "boolean" then
        bytes = value and "t" or "f"
    elseif kind == "table" then
        if depth > MAX_DEPTH then return false end
        local entries = {}
        for key, item in pairs(value) do
            out.keys = out.keys + 1
            local keyOut = { parts = {}, length = 0, keys = 0 }
            if out.keys > MAX_KEYS or type(key) == "table" or type(key) == "boolean"
                or not encode(key, keyOut, depth) then
                return false
            end
            entries[#entries + 1] = { key = table.concat(keyOut.parts), item = item }
        end
        table.sort(entries, function(a, b) return a.key < b.key end)
        out.parts[#out.parts + 1] = "{"
        out.length = out.length + 1
        for _, entry in ipairs(entries) do
            out.parts[#out.parts + 1] = entry.key
            out.length = out.length + #entry.key
            if out.length > Record.MAX_SIGNED_LENGTH or not encode(entry.item, out, depth + 1) then
                return false
            end
        end
        bytes = "}"
    else
        return false
    end
    out.parts[#out.parts + 1] = bytes
    out.length = out.length + #bytes
    return out.length <= Record.MAX_SIGNED_LENGTH
end

---The signed bytes of a record, whatever its kind: the prefix naming the kind, then every field but the signature and
---the ones left out, whatever their names. Nil when the record passes a limit or holds another kind of value than
---strings, integers, booleans and tables.
---@param prefix string
---@param record table
---@param leftOut table<string, true>? top-level fields left out besides the signature
---@return string?
function Record.SignedBytes(prefix, record, leftOut)
    local signed = {}
    for key, value in pairs(record) do
        if key ~= "sig" and not (leftOut and leftOut[key]) then signed[key] = value end
    end
    local out = { parts = { prefix }, length = #prefix, keys = 0 }
    if not encode(signed, out, 1) then return nil end
    return table.concat(out.parts)
end

local WITHOUT_REVISION = { rev = true }

---The signed bytes of an identity record.
---@param record WhosWho.IdentityRecord
---@return string? bytes nil past a limit
function Record.Canonical(record)
    return Record.SignedBytes("WWI", record)
end

---The signed bytes without the revision: equal for two records that say the same at different revisions.
---@param record WhosWho.IdentityRecord
---@return string? bytes nil past a limit
function Record.CanonicalWithoutRevision(record)
    return Record.SignedBytes("WWI", record, WITHOUT_REVISION)
end

---Sets record.sig.
---@param record WhosWho.IdentityRecord
---@param seedHex string private key, 64 hex characters
---@return WhosWho.SignedIdentityRecord signedRecord the same table, signed
function Record.Sign(record, seedHex)
    ---@cast record WhosWho.SignedIdentityRecord
    record.sig = Crypto.ToHex(Crypto.Ed25519.Sign(Record.Canonical(record), Crypto.FromHex(seedHex), Crypto.FromHex(record.id)))
    return record
end

---Slow (about 250 ms in game); call it from a coroutine, where it yields along the way (Crypto.Slice).
---@param signedRecord WhosWho.SignedIdentityRecord
---@return boolean
function Record.Verify(signedRecord)
    if not Record.Validate(signedRecord) or not signedRecord.sig then return false end
    return Crypto.Ed25519.Verify(Record.Canonical(signedRecord), Crypto.FromHex(signedRecord.sig), Crypto.FromHex(signedRecord.id))
end
