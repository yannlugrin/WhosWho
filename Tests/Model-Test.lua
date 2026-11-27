-- luacheck: allow defined, ignore 121 122 131 143
-- Offline suite: name rules, Record, Identity, People, automatic changes and Resolver on a fresh data table.
-- Run from the add-on root: lua Tests/Model-Test.lua [root]

local root = (arg and arg[1]) or "."
dofile(root .. "/Tests/Support/Bit.lua")

-- Game functions read by the model. time() and GetServerTime() are clocks the tests set.
local clock = 0
local serverTime = 1800000000
GetCursorPosition = function() return 0.5, 0.25 end
debugprofilestop = os.clock
GetTime = os.clock
time = function() return clock end
GetServerTime = function() return serverTime end
UnitGUID = function() return "Player-70-00000001" end
fastrandom = math.random
C_CreatureInfo = { GetClassInfo = function(classID) if classID <= 13 then return {} end end }
-- Edit Officer Note (12) and Modify Guild Info (13) for the guild master and rank index 1.
C_GuildInfo = { GuildControlGetRankFlags = function(rankOrder) return { [12] = rankOrder <= 2, [13] = rankOrder <= 2 } end }
strlenutf8 = function(s) return select(2, s:gsub("[^\128-\191]", "")) end

local ns = {}
for _, file in ipairs({
    "Crypto/Slicing.lua", "Crypto/SHA512.lua", "Crypto/Ed25519.lua", "Core/Store.lua", "Core/Migrations.lua", "Core/Record.lua",
    "Core/Identity.lua", "Core/AutomaticChanges.lua", "Core/People.lua", "Core/LinkedAccounts.lua", "Core/Resolver.lua", "Core/GuildSettings.lua", "Core/GuildRecord.lua", "Core/GuildList.lua", "Comm/Scopes.lua",
}) do
    assert(loadfile(root .. "/" .. file))("WhosWho", ns)
end

-- The Guild scope is the record's guild consent.
ns.settings = { scopes = { guild = true } }

local failures, checks = 0, 0
local function check(ok, label)
    checks = checks + 1
    if not ok then
        failures = failures + 1
        print("FAIL " .. label)
    end
end

local function fresh()
    ns.data = ns.Store.NewData()
    ns.People.Reset()
end

local G1, G2, G3, G4 = "Player-70-0000000A", "Player-70-0000000B", "Player-70-0000000C", "Player-70-0000000D"
local NORMAL, PVP = ns.Record.RULESET.Normal, ns.Record.RULESET.PvP
local WARRIOR, ROGUE, PRIEST, MAGE = 1, 4, 5, 8

local function count(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end

-- Names ---------------------------------------------------------------------------------------

do
    local T = ns.Record
    check(T.CleanName("  Bob   the  Tank ") == "Bob the Tank", "name trimmed and collapsed")
    check(T.CleanName("Okrãg") == "Okrãg", "accented name kept")
    check(T.CleanName(string.rep("ã", 25)) ~= nil, "length counts characters, not bytes")
    check(select(2, T.CleanName("a")) == "short", "one character refused")
    check(select(2, T.CleanName(string.rep("x", 26))) == "long", "26 characters refused")
    check(select(2, T.CleanName("a|cffff0000b")) == "invalid", "escape sequence refused")
    check(select(2, T.CleanName("a\1b")) == "invalid", "control character refused")
    check(T.CleanName("a\nb") == "a b", "newline collapsed like any space")
    check(T.CleanName(nil) == nil and select(2, T.CleanName(nil)) == nil, "no name stays no name")
end

-- Identity and Record ----------------------------------------------------------------------------

fresh()
do
    local I = ns.Identity
    I.EnsureKeys()
    local id = I.Id()
    check(type(id) == "string" and #id == 64, "keys created, identity ID is 64 hex characters")
    I.EnsureKeys()
    check(I.Id() == id, "keys never replaced")

    I.Refresh(G2, "Okrãg Sorn", NORMAL, WARRIOR, nil, 10)
    I.Refresh(G1, "Alt Two", PVP, MAGE, nil, 10)
    check(not I.IsRegistered(G1), "a new character is not registered yet")
    check(I.Revision() == 1, "touching an unlinked character keeps the revision")

    check(I.Nickname() == nil, "no nickname while no character is linked")
    I.Link(G2)
    I.Link(G1)
    check(I.Revision() == serverTime + 1, "each link bumps the revision, past the server time within the same second")
    check(I.LinkedCount() == 2, "linked characters counted")
    check(I.Main() == G2, "the first linked character becomes the main")
    check(I.Nickname() == "Okrãg Sorn", "without override, the nickname is the main character's name")
    I.Link(G1)
    check(I.Revision() == serverTime + 1, "linking twice does not bump")
    I.Refresh(G1, "Alt Renamed", PVP, MAGE, nil, 10)
    check(I.Revision() == serverTime + 2, "renaming a linked character bumps")
    I.Refresh(G1, "Alt Renamed", NORMAL, MAGE, nil, 10)
    check(I.Revision() == serverTime + 3, "a linked character moving ruleset bumps")
    I.Refresh(G1, "Alt Renamed", NORMAL, ROGUE, nil, 10)
    check(I.Revision() == serverTime + 3 and I.UnsignedRecord(true).chars[G1].classID == MAGE, "class kept from the first touch")
    clock = 2
    I.Refresh(G1, "Alt Renamed", NORMAL, MAGE, nil, 11)
    check(I.Revision() == serverTime + 3, "level and last seen do not bump")
    check(ns.data.identity.chars[G1].level == 11 and ns.data.identity.chars[G1].lastSeen == 2,
        "level and last seen refreshed at login")
    clock = 3
    I.Seen(G1, 12)
    check(ns.data.identity.chars[G1].level == 12 and ns.data.identity.chars[G1].lastSeen == 3 and I.Revision() == serverTime + 3,
        "level and last seen refreshed at logout, record unchanged")

    check(I.SetNickname("  Yann "), "nickname accepted")
    check(I.Nickname() == "Yann" and I.Revision() == serverTime + 4, "nickname cleaned, revision bumped")
    check(not I.SetNickname("x"), "short nickname refused")
    check(I.Nickname() == "Yann", "refused nickname leaves the old one")
    check(I.SetNickname(nil) and I.Nickname() == "Okrãg Sorn" and I.Revision() == serverTime + 5, "removing the override falls back to the main")
    check(I.UnsignedRecord(true).nickname == nil, "the main's name is not copied into the record's nickname")
    I.SetNickname("Yann")

    check(not I.SetMain(G4), "an unlinked character cannot be the main")
    check(I.SetMain(G1) and I.Main() == G1 and I.Revision() == serverTime + 7, "main changed, revision bumped")
    check(I.Nickname() == "Yann", "the override stays when the main changes")
    local dated = I.UnsignedRecord(true)
    check(dated.mainAt == serverTime and dated.nicknameAt == serverTime and dated.chars[G1].linkedAt == serverTime
        and dated.chars[G2].linkedAt == serverTime and dated.computer:find("^%x%x%x%x$") and dated.basedOn == nil,
        "the record dates the main, the nickname and each link, and tags this computer; nothing merged yet")
    check(I.UnsignedRecord(true).computer == dated.computer, "the computer's tag stays")

    local unsignedRecord = I.UnsignedRecord(true)
    check(ns.Record.Validate(unsignedRecord), "own record is valid: " .. tostring((select(2, ns.Record.Validate(unsignedRecord)))))
    check(count(unsignedRecord.chars) == 2 and unsignedRecord.chars[G1] and unsignedRecord.chars[G2], "linked characters in the record")

    local signed = I.SignedRecord(true)
    check(ns.Record.Verify(signed), "signed record verifies")
    local again = I.SignedRecord(true)
    check(again.sig == signed.sig, "signature reused while nothing changed")
    check(signed.guild.consent == true, "the record carries the Guild scope as its guild consent")
    ns.data.identity.signatures = { ["from an older record format"] = again.sig }
    check(ns.Record.Verify(I.SignedRecord(true)), "a signature over other bytes is made again")

    local tampered = I.SignedRecord(true)
    tampered.nickname = "Someone"
    check(not ns.Record.Verify(tampered), "changed nickname breaks the signature")
    tampered = I.SignedRecord(true)
    tampered.chars[G2].name = "Someone Else"
    check(ns.Record.Validate(tampered) and not ns.Record.Verify(tampered), "changed character breaks the signature")
    tampered = I.SignedRecord(true)
    tampered.junk = "added by a relay"
    check(not ns.Record.Verify(tampered), "an added field breaks the signature check")
    tampered = I.SignedRecord(true)
    tampered.chars[G2].junk = "added by a relay"
    check(not ns.Record.Verify(tampered), "a field added to a character breaks the signature check")

    serverTime = serverTime + 60
    I.Unlink(G1)
    check(count(I.UnsignedRecord(true).chars) == 1 and I.Revision() == serverTime,
        "unlinking removes the character and bumps: a later change takes the server time")
    check(I.Main() == G2, "unlinking the main makes another linked character the main")
    check(I.SignedRecord(true).sig ~= signed.sig and ns.Record.Verify(I.SignedRecord(true)), "new revision signed again")

    I.Unlink(G2)
    check(I.Nickname() == nil, "no nickname once nothing is linked, even with an override")

    I.Link(G1)
    I.Forget()
    check(not I.IsRegistered(G1) and not I.IsRegistered(G2), "forgetting leaves every character unregistered, linked or not")
    check(ns.data.identity.nickname == nil and I.Main() == nil, "forgetting removes the nickname and the main")
    check(I.AnnouncedRevision(G1) == nil and I.IsRemoved(G1),
        "a character unlinked by forgetting announces nothing and declares no identity")
end

-- Migrations --------------------------------------------------------------------------------------

do
    local data, settings = { identity = { rev = 1, chars = {} } }, {}
    ns.Migrations.Data(data)
    ns.Migrations.Settings(settings)
    check(data.migrationVersion == 0 and settings.migrationVersion == 0, "no live step yet: the counts start at 0")
    data.migrationVersion = 3
    ns.Migrations.Data(data)
    check(data.migrationVersion == 3, "a later release's number is kept, so its steps don't run again")
end

-- Record validation -------------------------------------------------------------------------------

do
    local R = ns.Record
    local base = function()
        return { v = R.VERSION, id = string.rep("a", 64), rev = 2, main = G1,
            chars = { [G1] = { name = "A B", ruleset = NORMAL, classID = MAGE } }, guild = { consent = true } }
    end
    check(R.Validate(base()), "base record valid")
    local r = base(); r.id = "xyz"
    check(not R.Validate(r), "bad id refused")
    r = base(); r.rev = 1.5
    check(not R.Validate(r), "fractional revision refused")
    r = base(); r.chars["Creature-0-1"] = { name = "C", ruleset = NORMAL, classID = MAGE }
    check(select(2, R.Validate(r)) == "guid", "non-player GUID refused")
    r = base(); r.nickname = "a|r"
    check(not R.Validate(r), "nickname with escape refused")
    r = base(); r.chars[G1].name = "A\31B"
    check(not R.Validate(r), "separator byte in a name refused")
    r = base(); r.chars[G1].name = string.rep("ã", 12) .. " " .. string.rep("é", 12)
    check(R.Validate(r), "25-character name, accented letters included")
    r = base(); r.chars[G1].classID = "MAGE"
    check(select(2, R.Validate(r)) == "character", "class given by name refused")
    r = base(); r.chars[G1].ruleset = 99
    check(select(2, R.Validate(r)) == "character", "unknown ruleset refused")
    r = base(); r.chars[G1].classID = 99
    check(select(2, R.Validate(r)) == "character", "unknown class refused")
    r = base(); r.rev = 2 ^ 31
    check(select(2, R.Validate(r)) == "rev", "revision past the maximum refused")
    r = base(); r.chars[G1].ruleset = 0
    check(select(2, R.Validate(r)) == "character", "ruleset 0 refused")
    r = base(); r.chars[G1].name = string.rep("a", 26)
    check(not R.Validate(r), "26-character name refused")
    r = base(); r.v = R.VERSION + 1
    check(select(2, R.Validate(r)) == "version", "a later version refused: it may hold a field not to ignore")
    r = base(); r.chars[G1].linkedAt, r.nicknameAt, r.mainAt, r.basedOn, r.computer = 5, 6, 7, 8, "0f3a"
    check(R.Validate(r), "dates of the link, the nickname and the main, the revision merged and the computer's tag")
    r = base(); r.chars[G1].linkedAt = 1.5
    check(select(2, R.Validate(r)) == "character", "a fractional link date refused")
    r = base(); r.mainAt = 0
    check(select(2, R.Validate(r)) == "times", "a main date of 0 refused")
    r = base(); r.basedOn = "8"
    check(select(2, R.Validate(r)) == "basedOn", "a revision merged given as text refused")
    r = base(); r.computer = "0F3A"
    check(select(2, R.Validate(r)) == "computer", "a computer's tag in capitals refused")
    r = base(); r.guild.nicknameAt = 5
    check(select(2, R.Validate(r)) == "guild", "a guild nickname date without the guild refused")
    r = base(); r.v = 1
    check(select(2, R.Validate(r)) == "version", "a record from 0.2.0, signed over a fixed list of fields, refused")
    r = base(); r.main = nil
    check(not R.Validate(r), "missing main refused")
    r = base(); r.main = G2
    check(not R.Validate(r), "main outside the characters refused")
    r = base(); r.guild = nil
    check(select(2, R.Validate(r)) == "guild", "missing guild consent refused")
    r = base(); r.guild.consent = "yes"
    check(select(2, R.Validate(r)) == "guild", "guild consent not a boolean refused")
    r = base(); r.guild.other = true
    check(R.Validate(r), "a guild field a later version adds is kept")

    r = base(); r.guild.id, r.guild.forced = 7, { [G1] = true }
    check(R.Validate(r), "the record sent to a guild's members holds that guild's entry, with the characters its rule adds")
    r = base(); r.guild.forced = { [G1] = true }
    check(select(2, R.Validate(r)) == "guild", "an entry without its guild refused")
    r = base(); r.guild.id, r.guild.forced = 7, {}
    check(select(2, R.Validate(r)) == "guild", "an empty set of forced characters refused")
    r = base(); r.guild.id, r.guild.forced = 7, { [G1] = "yes" }
    check(select(2, R.Validate(r)) == "guild", "a forced mark other than true refused")
    r = base(); r.guild.id, r.guild.forced = 7, { [G2] = true }
    check(select(2, R.Validate(r)) == "guild", "a forced character the record doesn't hold refused")
    r = base(); r.main = nil; r.guild.id, r.guild.main = 7, G1
    check(R.Validate(r), "a guild main stands for a main the record doesn't hold")
    r = base(); r.guild.id, r.guild.main = 7, G2
    check(select(2, R.Validate(r)) == "guild", "a guild main the record doesn't hold refused")
    r = base(); r.main = nil
    check(select(2, R.Validate(r)) == "main", "characters without a main or a guild main refused")
    r = base()
    local bytes = R.Canonical(r)
    r.guild.id, r.guild.forced = 7, { [G1] = true }
    check(R.Canonical(r) ~= bytes, "the guild entry is signed")
    r.guild.id, r.guild.forced = nil, nil
    check(R.Canonical(r) == bytes, "a record without one keeps its bytes")

    -- Fields a later version adds.
    r = base(); r.role = "Healer"; r.chars[G1].note = "alt"
    check(R.Validate(r) and R.Canonical(r) ~= R.Canonical(base()), "fields a later version adds are kept and signed")
    local reordered = {}
    for _, key in ipairs({ "guild", "chars", "main", "rev", "id", "v" }) do reordered[key] = base()[key] end
    check(R.Canonical(reordered) == R.Canonical(base()), "the signed bytes don't depend on the order of the keys")
    check(R.Canonical(base()) ~= ns.GuildSettings.Canonical(base()), "each kind of record signs under its own prefix")

    -- Limits of the signed bytes.
    r = base(); r.score = 1.5
    check(select(2, R.Validate(r)) == "limits", "a number that isn't an integer refused")
    r = base(); r.note = ("x"):rep(4097)
    check(select(2, R.Validate(r)) == "limits", "a string over 4 KB refused")
    r = base(); r.list = {}
    for i = 1, 1100 do r.list[i] = true end
    check(select(2, R.Validate(r)) == "limits", "more than 1 024 keys refused")
    r = base(); r.deep = { { { { { { true } } } } } }
    check(select(2, R.Validate(r)) == "limits", "tables deeper than 6 refused")
    r = base(); r.notes = {}
    for i = 1, 9 do r.notes[i] = ("x"):rep(4000) end
    check(select(2, R.Validate(r)) == "limits", "signed bytes over 32 KB refused")

    -- The largest legitimate record: 50 characters, names of 25 two-byte letters, the longest GUIDs, races, dates of
    -- reaching the highest level, and a guild's entry holding them all, forced, with its guild main.
    r = base(); r.chars, r.nickname = {}, string.rep("é", 25)
    r.guild.id, r.guild.forced = R.MAX_REVISION, {}
    for i = 1, R.MAX_CHARACTERS do
        local guid = ("Player-99999-%08X"):format(i)
        r.chars[guid] = { name = string.rep("é", 12) .. " " .. string.rep("è", 12), ruleset = 4, classID = 13,
            raceID = 99, maxLevelAt = R.MAX_REVISION }
        r.main, r.guild.main, r.guild.forced[guid] = guid, guid, true
    end
    r.accounts = {}
    for i = 1, R.MAX_ACCOUNTS do r.accounts[("%064x"):format(i)] = true end
    bytes = R.Canonical(r)
    check(R.Validate(r) and #bytes <= R.MAX_SIGNED_LENGTH / 2,
        ("the largest legitimate record, %d signed bytes, stays under half the limit"):format(bytes and #bytes or 0))

    -- The owner's other accounts.
    local OTHER = string.rep("b", 64)
    r = base(); r.accounts = { [OTHER] = true }
    check(R.Validate(r) and R.Canonical(r) ~= R.Canonical(base()), "a main identity's other accounts are valid and signed")
    r = base(); r.partOf = OTHER
    check(R.Validate(r) and R.Canonical(r) ~= R.Canonical(base()), "the main identity an account is part of is valid and signed")
    r = base(); r.accounts = {}
    check(select(2, R.Validate(r)) == "accounts", "an empty list of accounts refused")
    r = base(); r.accounts = OTHER
    check(select(2, R.Validate(r)) == "accounts", "accounts that aren't a list refused")
    r = base(); r.accounts = { xyz = true }
    check(select(2, R.Validate(r)) == "accounts", "an account that isn't an ID refused")
    r = base(); r.accounts = { [OTHER] = "yes" }
    check(select(2, R.Validate(r)) == "accounts", "an account mark other than true refused")
    r = base(); r.accounts = { [r.id] = true }
    check(select(2, R.Validate(r)) == "accounts", "a record listing its own ID refused")
    r = base(); r.accounts = {}
    for i = 1, R.MAX_ACCOUNTS + 1 do r.accounts[("%064x"):format(i)] = true end
    check(select(2, R.Validate(r)) == "accounts", "more accounts than the maximum refused")
    r = base(); r.partOf = "xyz"
    check(select(2, R.Validate(r)) == "partOf", "a main identity that isn't an ID refused")
    r = base(); r.partOf = r.id
    check(select(2, R.Validate(r)) == "partOf", "a record part of itself refused")
    r = base(); r.accounts, r.partOf = { [OTHER] = true }, string.rep("c", 64)
    check(select(2, R.Validate(r)) == "partOf", "both a list of accounts and a main identity refused")
end

-- My other accounts --------------------------------------------------------------------------------

fresh()
do
    local I, R = ns.Identity, ns.Record
    I.EnsureKeys()
    I.Refresh(G1, "Ann Main", NORMAL, MAGE, nil, 10)
    I.Link(G1)
    local B, C = string.rep("b", 64), string.rep("c", 64)

    local revision = I.Revision()
    check(not I.AddAccount("xyz") and not I.AddAccount(I.Id()) and I.Revision() == revision,
        "an invalid ID or my own is not an account, and changes nothing")
    check(select(2, I.AddAccount("xyz")) == "invalid" and select(2, I.AddAccount(I.Id())) == "own"
        and select(2, I.SetPartOf("xyz")) == "invalid" and select(2, I.SetPartOf(I.Id())) == "own",
        "an invalid ID and my own are told apart")
    check(I.AddAccount(B) and I.Revision() == revision + 1, "adding an account bumps")
    check(I.AddAccount(B) and I.Revision() == revision + 1, "adding it again changes nothing")
    check(not I.SetPartOf(C) and I.UnsignedRecord(true).partOf == nil, "an account with other accounts can't be part of another")
    check(select(2, I.SetPartOf(C)) == "role" and I.Accounts()[B] == true and I.PartOf() == nil, "the refusal says why")

    local record = I.UnsignedRecord(true)
    check(R.Validate(record) and record.accounts[B] == true, "the record lists it")
    record.accounts[C] = true
    check(I.UnsignedRecord(true).accounts[C] == nil, "the record holds a copy of the list")
    check(I.UnsignedRecord(false).accounts == nil and I.UnsignedRecord(false, 7, NORMAL).accounts == nil,
        "a record without the general part doesn't list them")
    local signed = I.SignedRecord(true)
    check(R.Verify(signed), "the record with accounts verifies")

    I.RemoveAccount(C)
    check(I.Revision() == revision + 1, "removing an account not listed changes nothing")
    I.RemoveAccount(B)
    check(I.Revision() == revision + 2 and I.UnsignedRecord(true).accounts == nil, "removing the last one leaves no list")

    for i = 1, R.MAX_ACCOUNTS do check(I.AddAccount(("%064x"):format(i)), "accounts up to the maximum") end
    check(not I.AddAccount(B) and R.Validate(I.UnsignedRecord(true)), "past the maximum refused")
    check(select(2, I.AddAccount(B)) == "full", "past the maximum says why")
    for i = 1, R.MAX_ACCOUNTS do I.RemoveAccount(("%064x"):format(i)) end

    revision = I.Revision()
    check(not I.SetPartOf("xyz") and not I.SetPartOf(I.Id()) and I.Revision() == revision,
        "an invalid ID or my own is not a main identity, and changes nothing")
    check(I.SetPartOf(B) and I.Revision() == revision + 1, "declaring the main identity bumps")
    check(I.SetPartOf(B) and I.Revision() == revision + 1, "declaring it again changes nothing")
    check(not I.AddAccount(C) and I.UnsignedRecord(true).accounts == nil, "an account part of another can't have other accounts")
    check(select(2, I.AddAccount(C)) == "role" and I.PartOf() == B and I.Accounts() == nil, "that refusal says why")
    record = I.UnsignedRecord(true)
    check(R.Validate(record) and record.partOf == B, "the record names it")
    check(I.UnsignedRecord(false).partOf == nil and I.UnsignedRecord(false, 7, NORMAL).partOf == nil,
        "a record without the general part doesn't name it")
    check(R.Verify(I.SignedRecord(true)), "the record with a main identity verifies")
    check(I.SetPartOf(nil) and I.Revision() == revision + 2 and I.UnsignedRecord(true).partOf == nil, "clearing it bumps")

    local code = I.LinkCode("Ann Main")
    check(code == I.Id() .. "-Ann-Main", "a link code holds my ID and the character's whole name, without a space")
    check(select(2, I.LinkWithCode("xyz", false)) == "invalid" and select(2, I.LinkWithCode(B, false)) == "invalid"
        and select(2, I.LinkWithCode(code, false)) == "own", "a code without a name, and my own, are refused")
    check(I.LinkWithCode("  " .. B .. "-Bea\n-Main ", false) and I.Accounts()[B] == true
        and I.AccountCharacters()[B] == "Bea Main", "a code's spaces are cleaned, its character kept")
    revision = I.Revision()
    check(I.LinkWithCode(B .. "-Bea-Alt", false) and I.AccountCharacters()[B] == "Bea Alt" and I.Revision() == revision,
        "a newer code replaces the character, and makes no revision")
    check(I.UnsignedRecord(true).accountCharacters == nil, "the character stays out of the record")
    I.RemoveAccount(B)
    check(I.AccountCharacters() == nil, "removing the account forgets its character")
    check(I.LinkWithCode(B .. "-Bea-Main", true) and I.PartOf() == B and I.AccountCharacters()[B] == "Bea Main",
        "a code links to a main identity too")
    check(I.SetPartOf(nil) and I.AccountCharacters() == nil, "clearing the main identity forgets its character")

    I.LinkWithCode(B .. "-Bea-Main", false)
    I.Forget()
    check(I.UnsignedRecord(true).accounts == nil and I.AccountCharacters() == nil, "forgetting removes my other accounts")
    I.SetPartOf(B)
    I.Forget()
    check(I.UnsignedRecord(true).partOf == nil, "forgetting removes my main identity")
    I.SetPartOf(B)
    revision = I.Revision()
    I.Forget()
    check(I.Revision() == revision + 1, "forgetting only a main identity still makes a revision")
end

-- A character's race and when it reached the highest level, in my record.
fresh()
do
    local I, R = ns.Identity, ns.Record
    I.EnsureKeys()
    I.Refresh(G1, "Ann Main", NORMAL, MAGE, 3, 10)
    I.Link(G1)
    local revision = I.Revision()
    check(I.UnsignedRecord(true).chars[G1].raceID == 3, "the record gives the character's race")
    I.Refresh(G1, "Ann Main", NORMAL, MAGE, nil, 10)
    check(I.Revision() == revision and I.UnsignedRecord(true).chars[G1].raceID == 3, "a race the game doesn't give keeps the saved one")
    I.Refresh(G1, "Ann Main", NORMAL, MAGE, 7, 10)
    check(I.Revision() == revision + 1 and I.UnsignedRecord(true).chars[G1].raceID == 7, "a race change bumps")
    clock = 50
    I.ReachedMaxLevel(G1)
    check(I.Revision() == revision + 2 and I.UnsignedRecord(true).chars[G1].maxLevelAt == 50,
        "reaching the highest level bumps, with when")

    local record = I.UnsignedRecord(true)
    record.chars[G1].raceID = 0
    check(select(2, R.Validate(record)) == "character", "a race that isn't a positive integer is refused")
    record = I.UnsignedRecord(true)
    record.chars[G1].maxLevelAt = 1.5
    check(select(2, R.Validate(record)) == "character", "a date that isn't a positive integer is refused")
    record = I.UnsignedRecord(true)
    record.chars[G1].raceID, record.chars[G1].maxLevelAt = nil, nil
    check(R.Validate(record), "both are optional: an older record has neither")
end

-- My identity taken by another computer ------------------------------------------------------------

do
    local I, R = ns.Identity, ns.Record
    local G5 = "Player-70-0000000E"
    local function copy(t)
        local out = {}
        for k, v in pairs(t) do out[k] = type(v) == "table" and copy(v) or v end
        return out
    end

    -- The first computer: G1 my main, G2 linked, G3 unlinked, G4 never answered; a nickname and another account.
    fresh()
    clock = 100
    I.EnsureKeys()
    for guid, name in pairs({ [G1] = "Ann Main", [G2] = "Ann Alt", [G3] = "Ann Old", [G4] = "Ann New" }) do
        I.Refresh(guid, name, NORMAL, MAGE, nil, 10)
    end
    I.Link(G1)
    I.Link(G2)
    I.Link(G3)
    I.Unlink(G3)
    I.SetNickname("Annie")
    local otherAccount = ("%064x"):format(9)
    I.AddAccount(otherAccount)
    I.LoggedOut(G1)
    I.SetLastBroadcastRevision(I.Revision())
    local id, revision, firstRecord = I.Id(), I.Revision(), I.SignedRecord(true)
    local transfer = I.Transfer()
    check(transfer.id == id and transfer.seed and transfer.chars[G3].removedAt and transfer.accounts[otherAccount],
        "the transfer holds the keys, the characters and the links")
    check(transfer.signatures == nil and transfer.lastLogout == nil and transfer.lastBroadcastRevision == nil,
        "but not the signatures, nor this computer's last logout and announcement")

    -- The second computer made its own identity, with G2 last played there, G3 linked, G5 only linked there.
    fresh()
    clock = 200
    I.EnsureKeys()
    local secondId = I.Id()
    I.Refresh(G2, "Ann Renamed", NORMAL, MAGE, nil, 12)
    I.Refresh(G3, "Ann Old", NORMAL, MAGE, nil, 10)
    I.Refresh(G5, "Ann Fifth", NORMAL, MAGE, nil, 10)
    I.Link(G2)
    I.Link(G3)
    I.Link(G5)
    I.LoggedOut(G5)
    local secondTag = I.UnsignedRecord(true).computer
    ns.People.Accept(firstRecord)
    check(ns.People.Get(id) ~= nil, "this computer knew the first one's identity as a person")

    local before = I.Revision()
    check(not I.Import("x") and not I.Import({}) and I.Id() == secondId and I.Revision() == before,
        "what isn't a transfer is refused, and changes nothing")
    local wrong = copy(transfer)
    wrong.seed = ("%064x"):format(1)
    check(not I.Import(wrong) and I.Id() == secondId, "a seed that isn't the ID's is refused")
    wrong = copy(transfer)
    wrong.main = G4
    check(not I.Import(wrong), "a main that isn't linked is refused")
    wrong = copy(transfer)
    wrong.chars[G1].classID = "mage"
    check(not I.Import(wrong), "a character that isn't one is refused")

    check(I.Import(copy(transfer)) and I.Id() == id and I.Nickname() == "Annie" and I.Main() == G1,
        "the identity taken has the first computer's keys, nickname and main")
    check(I.IsLinked(G1) and I.IsLinked(G2) and not I.IsLinked(G3) and I.IsRemoved(G3) and not I.IsRegistered(G4),
        "the first computer's link, unlink and unanswered character are kept")
    check(I.IsLinked(G5) and I.Revision() == revision + 1 and I.UnsignedRecord(true).chars[G5] ~= nil,
        "a character only linked here stays linked, in a new revision")
    check(I.Characters()[G2].name == "Ann Renamed" and I.Characters()[G2].level == 12,
        "the entry last played is kept")
    check(I.LastLogout().guid == G5 and I.LastBroadcastRevision() == nil,
        "this computer's last logout is kept, and its next login announces")
    check(I.Accounts()[otherAccount] and ns.People.Get(id) == nil, "the links come along, and I am no longer a person")
    check(R.Verify(I.SignedRecord(true)), "the record is signed with the key taken")
    check(I.UnsignedRecord(true).basedOn == revision and I.UnsignedRecord(true).computer == secondTag,
        "the identity taken includes the code's revision, and the record keeps this computer's tag")

    -- Nothing linked only here: the same revision as the first computer's.
    fresh()
    I.EnsureKeys()
    I.Refresh(G1, "Ann Main", NORMAL, MAGE, nil, 10)
    I.Link(G1)
    check(I.Import(copy(transfer)) and I.Revision() == revision, "the revision stays the first computer's")
end

-- My other computer's record merged ----------------------------------------------------------------

do
    local I, R = ns.Identity, ns.Record
    local G5, G6 = "Player-70-0000000E", "Player-70-0000000F"
    local CLUB = 4242

    -- Here: G1 my main, G2 and G3 linked, G4 unlinked; then G3 linked again, later.
    fresh()
    serverTime = 1800001000
    I.EnsureKeys()
    for guid, name in pairs({ [G1] = "Ann Main", [G2] = "Ann Alt", [G3] = "Ann Third", [G4] = "Ann Old" }) do
        I.Refresh(guid, name, NORMAL, MAGE, nil, 10)
    end
    I.Link(G1)
    I.Link(G2)
    I.Link(G4)
    serverTime = serverTime + 10
    I.Unlink(G4)
    serverTime = serverTime + 10
    I.Link(G3)
    local id = I.Id()

    -- A record of mine my other computer made, at that revision, including mine up to basedOn.
    local function otherRecord(rev, basedOn, chars, fields)
        local record = { v = R.VERSION, id = id, rev = rev, basedOn = basedOn, chars = {}, guild = { consent = true },
            computer = "ffff" }
        for guid, linkedAt in pairs(chars) do
            record.chars[guid] = { name = "Other " .. guid:sub(-1), ruleset = NORMAL, classID = MAGE,
                linkedAt = linkedAt ~= false and linkedAt or nil }
        end
        for key, value in pairs(fields or {}) do record[key] = value end
        return record
    end

    -- Only a guild's entry: the characters it leaves out stay, whatever the times.
    serverTime = serverTime + 10
    local guildOnly = otherRecord(serverTime, serverTime, { [G1] = 1800000900 },
        { guild = { consent = true, id = CLUB, main = G1 } })
    local changes = I.MergeOtherComputer(guildOnly)
    check(I.IsLinked(G2) and I.IsLinked(G3) and #changes.unlinked == 0,
        "a record without the general part unlinks nothing it leaves out")
    check(I.Revision() > guildOnly.rev and I.UnsignedRecord(true).basedOn == guildOnly.rev
        and not I.IsUnmerged(guildOnly.rev), "a new revision, later than the record's, which it now includes")

    -- The general part: G2 left out, linked before the revision it includes, is unlinked; G3, linked later, stays. G4,
    -- linked there before it was unlinked here, stays unlinked; G5 is new. G6, added by a guild's rule, is not linked.
    -- Between G2's link and G3's.
    local basedOn = 1800001015
    serverTime = serverTime + 10
    changes = I.MergeOtherComputer(otherRecord(serverTime, basedOn,
        { [G1] = 1800000900, [G4] = 1800000950, [G5] = serverTime - 5, [G6] = false },
        { main = G5, mainAt = serverTime - 5, nickname = "Annie", nicknameAt = serverTime - 5 }))
    check(not I.IsLinked(G2) and I.IsRemoved(G2) and I.IsLinked(G3),
        "a character left out is unlinked when linked by the revision the record includes, kept when linked later")
    check(not I.IsLinked(G4) and I.IsLinked(G5) and I.Characters()[G5].level == nil and not I.IsRegistered(G6),
        "an unlink here later than the link there stays; a new character is linked, unknown till played; a forced one isn't")
    check(table.concat(changes.linked, ",") == "Other E" and table.concat(changes.unlinked, ",") == "Ann Alt"
        and changes.values == 2, "the changes name the characters linked and unlinked, and count the values taken")
    check(I.Main() == G5 and I.Nickname() == "Annie", "the main and the nickname set later there")

    -- An older main and nickname there, a full record, another account's nickname: nothing of them.
    I.SetNickname("Mine")
    local full = {}
    for i = 1, R.MAX_CHARACTERS do full[("Player-70-%08X"):format(0x100 + i)] = 1800000900 end
    full[G1] = 1800000900
    serverTime = serverTime + 10
    I.MergeOtherComputer(otherRecord(serverTime, I.Revision(), full,
        { main = G1, mainAt = 1800000900, nickname = "Main Ann", nicknameAt = serverTime - 1, partOf = ("%064x"):format(7) }))
    check(I.Main() == G5 and I.Nickname() == "Mine" and I.IsLinked(G3) and I.IsLinked(G5),
        "an older main stays; a record that is another account's keeps my nickname; a full record unlinks nothing")

    -- A guild entry: its main left out when it is the record's main; the times decide.
    serverTime = serverTime + 10
    I.MergeOtherComputer(otherRecord(serverTime, I.Revision(), { [G5] = 1800000900 },
        { main = G5, mainAt = 1800000900, guild = { consent = true, id = CLUB, nickname = "Guild Ann",
            nicknameAt = serverTime - 1, mainAt = serverTime - 1 } }))
    check(ns.data.identity.guilds[CLUB].main == G5 and I.GuildNickname(CLUB) == "Guild Ann",
        "a guild entry's main and nickname set later there; its main is the record's when the entry leaves it out")
end

-- The record of a guild's members ------------------------------------------------------------------

fresh()
do
    local I = ns.Identity
    I.EnsureKeys()
    ns.GuildSettings.Change(7, { enable = true, enforceLinking = true }, G1, 1000)
    -- G1 my main, outside the guild; G2 linked and G3 not linked in guild 7; G4 not linked, outside it.
    I.Refresh(G1, "Ann Main", NORMAL, MAGE, nil, 10)
    I.Link(G1)
    I.Refresh(G2, "Ann Zed", NORMAL, MAGE, nil, 10)
    I.Link(G2)
    I.Refresh(G3, "Ann Alt", NORMAL, MAGE, nil, 10)
    I.Refresh(G4, "Ann Other", NORMAL, MAGE, nil, 10)
    I.SetGuild(G2, 7)
    I.SetGuild(G3, 7)

    local everyone = I.UnsignedRecord(true)
    check(count(everyone.chars) == 2 and not everyone.chars[G3] and everyone.guild.id == nil,
        "everyone else gets my linked characters, without a guild entry")
    local guild = I.UnsignedRecord(true, 7, NORMAL)
    check(ns.Record.Validate(guild) and count(guild.chars) == 3 and guild.main == G1 and guild.guild.id == 7,
        "the guild's members get my linked characters and my characters in the guild, with my main and the guild's entry")
    check(guild.guild.forced[G3] and not guild.chars[G4] and not guild.guild.forced[G2],
        "the characters only the rule adds are listed as forced")
    check(guild.guild.main == G2, "my main outside the guild: the first linked character in it is the guild main")
    check(count(I.UnsignedRecord(true, 7, ns.Record.RULESET.PvP).chars) == 2, "a guild is its club ID and its ruleset")

    ns.settings.scopes.guild = false
    guild = I.UnsignedRecord(false, 7, NORMAL)
    check(ns.Record.Validate(guild) and count(guild.chars) == 2 and guild.main == nil
        and guild.guild.forced[G2] and guild.guild.forced[G3] and guild.guild.main == G2,
        "Guild scope off: only my characters in the guild, all forced, under the guild main")
    check(count(I.UnsignedRecord(true).chars) == 2, "everyone else's record doesn't change")

    I.SetGuild(G1, 7)
    guild = I.UnsignedRecord(true, 7, NORMAL)
    check(guild.main == G1 and guild.guild.main == nil, "my main in the guild: no guild main")
    ns.settings.scopes.guild = true

    local signed = I.SignedRecord(true, 7, NORMAL)
    check(ns.Record.Verify(signed) and ns.Record.Verify(I.SignedRecord(true)), "each record is signed apart")
    check(I.SignedRecord(true, 7, NORMAL).sig == signed.sig, "and its signature kept while its bytes stay the same")

    check(not I.AllLinkedInGuild(7, NORMAL) and I.AllLinkedInGuild(8, NORMAL), "a character of mine in the guild isn't linked")
    local revision = I.Revision()
    I.SetEnforcedLinkingOptIn(7, false)
    check(I.EnforcedLinkingOptIn(7) == false and I.Revision() == revision, "refusing the guild's rule changes no record")
    I.SetEnforcedLinkingOptIn(7, true)
    check(I.EnforcedLinkingOptIn(7) == true and I.Revision() == revision + 1, "opting in does")
    I.SetEnforcedLinkingOptIn(7, nil)
    check(I.EnforcedLinkingOptIn(7) == nil and I.Revision() == revision + 2, "and so does dropping it")

    I.SetGuild(G1, nil)
    I.SetGuildMain(G3)
    guild = I.UnsignedRecord(true, 7, NORMAL)
    check(guild.guild.main == G3 and not guild.guild.forced[G2], "the guild main I chose comes before a linked character")
end

-- My main and my nickname in a guild ---------------------------------------------------------------

fresh()
do
    local I, R = ns.Identity, ns.Record
    I.EnsureKeys()
    -- G1 my main and G2 linked in guild 8, which doesn't enforce linking; G3 not linked in it.
    I.Refresh(G1, "Ann Main", NORMAL, MAGE, nil, 10)
    I.Link(G1)
    I.Refresh(G2, "Ann Zed", NORMAL, MAGE, nil, 10)
    I.Link(G2)
    I.Refresh(G3, "Ann Alt", NORMAL, MAGE, nil, 10)
    I.SetGuild(G1, 8)
    I.SetGuild(G2, 8)
    I.SetGuild(G3, 8, "Ashen Covenant")
    I.SetGuild(G3, 8)
    check(I.Characters()[G3].guild.name == "Ashen Covenant", "a guild's name is kept until the game gives another")
    check(not I.HasGuildContent(8) and I.UnsignedRecord(true, 8, NORMAL).guild.id == nil,
        "a guild where I chose nothing gets everyone's record")

    local revision = I.Revision()
    check(I.SetGuildNickname(8, "  Annie ") and I.Revision() == revision + 1 and I.HasGuildContent(8),
        "a guild nickname bumps, and gives the guild a record of its own")
    check(I.SetGuildNickname(8, "Annie") and I.Revision() == revision + 1, "the same nickname again doesn't")
    local guild = I.UnsignedRecord(true, 8, NORMAL)
    check(guild.guild.nicknameAt == serverTime and guild.guild.mainAt == nil, "its entry dates the guild nickname")
    check(R.Validate(guild) and guild.guild.id == 8 and guild.guild.nickname == "Annie" and guild.guild.main == nil
        and guild.guild.forced == nil and count(guild.chars) == 2,
        "its entry holds the nickname, no guild main and no forced character: the guild doesn't enforce linking")
    check(I.UnsignedRecord(true).guild.id == nil and I.UnsignedRecord(true, 9, NORMAL).guild.id == nil,
        "everyone else's record and another guild's hold none")
    check(R.ShownNickname(guild, 8) == "Annie" and R.ShownNickname(guild, 9) == nil
        and R.ShownNickname(I.UnsignedRecord(true), 8) == nil,
        "the record shows the guild nickname in that guild, otherwise its own")
    check(not I.SetGuildNickname(8, string.rep("a", 40)) and I.UnsignedRecord(true, 8, NORMAL).guild.nickname == "Annie",
        "a nickname too long is refused")

    I.SetGuildMain(G2)
    check(I.Revision() == revision + 2 and I.UnsignedRecord(true, 8, NORMAL).guild.main == G2
        and I.UnsignedRecord(true, 8, NORMAL).guild.mainAt == serverTime,
        "the guild main I chose, my main being in the guild too, dated")
    I.SetGuildMain(G2)
    check(I.Revision() == revision + 2, "choosing it again doesn't bump")
    I.SetGuildMain(G3)
    check(I.UnsignedRecord(true, 8, NORMAL).guild.main == nil, "a guild main not in the record isn't shown")
    I.SetGuildMain(G1)
    check(I.UnsignedRecord(true, 8, NORMAL).guild.main == nil, "my main chosen: no guild main")

    I.SetGuildNickname(8, nil)
    check(I.HasGuildContent(8) and I.UnsignedRecord(true, 8, NORMAL).guild.id == nil,
        "without a nickname, my main chosen there says nothing: no entry")

    local record = I.UnsignedRecord(true)
    record.guild.nickname = "Annie"
    check(select(2, R.Validate(record)) == "guild", "a guild nickname without its guild refused")
    record.guild.id, record.guild.nickname = 8, ""
    check(select(2, R.Validate(record)) == "guild", "a guild nickname that isn't a name refused")
end

-- People: shared identities ------------------------------------------------------------------------

local function makeRecord(id, rev, guids, nickname)
    local chars = {}
    for i, g in ipairs(guids) do chars[g] = { name = "N" .. i, ruleset = NORMAL, classID = MAGE } end
    return { v = ns.Record.VERSION, id = id, rev = rev, nickname = nickname, main = guids[1], chars = chars, guild = { consent = true } }
end
local INFO = { name = "Tank Bob", ruleset = NORMAL, classID = WARRIOR }
local G5 = "Player-70-0000000E"

-- The ID of the person holding the character, nil when none does.
local function holderId(guid)
    local person = ns.People.Find(guid)
    return person and person.id
end

local function state(guid)
    local _, c = ns.People.Find(guid)
    return c and c.state
end

-- The index kept up to date change by change gives the same answers as one rebuilt from the saved data.
local function indexMatchesSavedData(guids)
    local before = {}
    for i, guid in ipairs(guids) do before[i] = holderId(guid) or false end
    ns.People.Reset()
    for i, guid in ipairs(guids) do
        if (holderId(guid) or false) ~= before[i] then return false end
    end
    return true
end

-- My linked accounts: their records are held apart from the people I hold.
fresh()
do
    local I, P, LA = ns.Identity, ns.People, ns.LinkedAccounts
    I.EnsureKeys()
    local own, A, B = I.Id(), string.rep("a", 64), string.rep("b", 64)
    I.Refresh(G4, "My Char", NORMAL, MAGE, nil, 10)
    I.Link(G4)
    local changes = 0
    LA.OnChanged(function() changes = changes + 1 end)

    -- A person I knew, with my nickname and note, becomes my linked account.
    P.Accept(makeRecord(A, 1, { G1, G2 }, "Ann"))
    P.Rename(A, "My Ann")
    P.SetNote(A, "a note")
    I.AddAccount(A)
    check(P.Get(A) == nil and P.All()[A] == nil and P.Find(G1) == nil, "linked, the person leaves People")
    check(LA.Nickname(A) == "Ann" and LA.Holding(G1) == A and LA.List()[1].id == A, "and its record is held here")
    check(LA.List()[1].waiting, "the account waits until its record declares mine")
    check(ns.Resolver.Resolve(G1).nickname == "My Char" and not ns.Resolver.Resolve(G1).mine,
        "its characters go by my nickname, and aren't this account's")
    check(not P.IsNewer(A, 99), "People wants no record of it")

    -- Newer records come here, and decide the characters.
    local record = makeRecord(A, 2, { G1, G2 }, "Ann")
    record.partOf = own
    LA.Accept(record)
    check(not LA.List()[1].waiting and not LA.IsNewer(A, 2) and LA.IsNewer(A, 3) and changes > 0,
        "a newer record declaring mine ends the wait")
    local withoutGeneral = makeRecord(A, 3, { G1 }, "Ann")
    withoutGeneral.main = nil
    LA.Accept(withoutGeneral)
    check(LA.IsNewer(A, 3), "a record without the general part is refused: it says what a guild gets")
    LA.DeclaredNoIdentity(G2)
    check(LA.Characters(A)[G2] == nil and LA.Holding(G2) == nil and LA.Characters(A)[G1] ~= nil,
        "a character declaring no identity leaves, the record stays")
    LA.DeclaredNoIdentity(G1)
    check(next(LA.Characters(A)) == nil and LA.Nickname(A) == "Ann" and LA.List()[1].id == A, "the last one too: the account stays")
    local linkedAgain = makeRecord(A, 4, { G1, G2 }, "Annie")
    linkedAgain.partOf = own
    LA.Accept(linkedAgain)
    check(LA.Characters(A)[G1] ~= nil and LA.Characters(A)[G2] ~= nil and ns.data.noIdentity[G1] == nil,
        "a newer record brings them back, and leaves People's marks alone")
    LA.DeclaredNoIdentity(G2)

    -- The link ends: the person is back, with what I gave it and the newest record.
    I.RemoveAccount(A)
    local person = P.Get(A)
    check(person ~= nil and person.customNickname == "My Ann" and person.note == "a note", "removed, the person is back with my nickname and note")
    check(person.signedRecord.rev == 4 and person.nickname == "Annie" and P.Find(G1) == person, "with the newest record")
    check(P.Find(G2) == nil and ns.data.noIdentity[G2] ~= nil, "without the character that declared no identity")
    check(LA.Nickname(A) == nil and LA.Holding(G1) == nil and next(LA.List()) == nil, "and nothing is held here")
    check(P.IsNewer(A, 5), "People wants its records again")

    -- Never known: nothing moves, and its record becomes a person when the link ends.
    I.SetPartOf(B)
    check(I.Nickname() ~= "Bea" and P.Get(B) == nil and LA.List()[1].waiting, "a main identity I never knew holds nothing yet")
    local mainRecord = makeRecord(B, 1, { G3 }, "Bea")
    mainRecord.accounts = { [own] = true }
    LA.Accept(mainRecord)
    check(I.Nickname() == "Bea" and not LA.List()[1].waiting, "its record gives the name I go by")
    I.SetPartOf(nil)
    check(I.Nickname() ~= "Bea" and P.Get(B).nickname == "Bea" and LA.Holding(G3) == nil, "the link ends: it is a person")
end

-- Another player's two accounts: one person once the records I hold declare each other.
fresh()
do
    local P, Res = ns.People, ns.Resolver
    local A, B, C = string.rep("a", 64), string.rep("b", 64), string.rep("c", 64)
    local changes = 0
    P.OnChanged(function() changes = changes + 1 end)

    local mainRecord = makeRecord(A, 1, { G1, G2 }, "Ann")
    mainRecord.accounts = { [B] = true }
    local otherRecord = makeRecord(B, 1, { G3 }, "Ann")
    otherRecord.partOf = A

    P.Accept(otherRecord)
    check(P.JoinedMainId(B) == nil and P.All()[B] ~= nil, "alone, an account declaring a main identity stands alone")
    P.Rename(B, "My Bea")
    P.SetNote(B, "note on B")
    P.Accept(makeRecord(A, 1, { G1, G2 }, "Ann"))
    check(P.JoinedMainId(B) == nil and P.All()[A] ~= nil and P.All()[B] ~= nil, "two people until the main identity declares it back")

    P.Accept({ v = mainRecord.v, id = A, rev = 2, nickname = "Ann", main = G1, chars = mainRecord.chars, guild = mainRecord.guild,
        accounts = { [B] = true } })
    check(P.JoinedMainId(B) == A and P.JoinedMainId(A) == nil, "the two records declare each other: the account joins")
    check(P.All()[A] ~= nil and P.All()[B] == nil, "one person in the list")
    local shown = P.Shown(B)
    check(shown.id == A and shown.main == G1 and shown.signedRecord.id == A, "under the main identity's ID and main")
    check(shown.chars[G1] and shown.chars[G2] and shown.chars[G3], "with every account's characters")
    check(shown.customNickname == "My Bea" and shown.note == "note on B", "my nickname and note on the account show until the main has its own")
    check(P.Nickname(B) == "My Bea" and P.Nickname(A) == "My Bea" and Res.Resolve(G3).nickname == "My Bea", "wherever the name is read")

    -- My edits go to the main identity; nothing is deleted, and each account keeps its own record.
    P.Rename(A, "My Ann")
    P.SetNote(A, "note on A")
    check(P.Nickname(B) == "My Ann" and P.Shown(B).note == "note on A", "the main identity's own come first")
    check(P.Get(B).customNickname == "My Bea" and P.Get(B).note == "note on B", "the account's stay saved")
    check(P.Get(A).chars[G3] == nil and P.Get(B).chars[G1] == nil and P.Get(B).signedRecord.id == B, "and saved data isn't joined")
    check(P.Find(G3).id == B, "a character's holder stays its own account")
    check(select(2, P.Find(G3)).state == "listed", "a character keeps its state until met")

    -- The link ends: two people again, as they were.
    P.Accept({ v = mainRecord.v, id = A, rev = 3, nickname = "Ann", main = G1, chars = mainRecord.chars, guild = mainRecord.guild })
    check(P.JoinedMainId(B) == nil and P.All()[B] ~= nil and P.Nickname(B) == "My Bea" and P.Shown(B).id == B, "no longer declared: two people again")

    -- Another main identity's list doesn't join it.
    P.Accept({ v = mainRecord.v, id = C, rev = 1, nickname = "Cid", main = G4,
        chars = { [G4] = { name = "N1", ruleset = NORMAL, classID = MAGE } }, guild = mainRecord.guild, accounts = { [B] = true } })
    check(P.JoinedMainId(B) == nil and P.All()[C] ~= nil and P.All()[B] ~= nil, "a main identity the account doesn't declare doesn't join it")

    -- Forgetting the person forgets both.
    P.Accept({ v = mainRecord.v, id = A, rev = 4, nickname = "Ann", main = G1, chars = mainRecord.chars, guild = mainRecord.guild,
        accounts = { [B] = true } })
    check(P.JoinedMainId(B) == A, "joined again")
    changes = 0
    P.Forget(A)
    check(P.Get(A) == nil and P.Get(B) == nil and P.Find(G3) == nil and changes == 1, "forgetting the person forgets both accounts, in one change")
end

fresh()
do
    local P = ns.People
    local A, B = string.rep("a", 64), string.rep("b", 64)

    local Z = string.rep("f", 64)
    check(not P.Confirm(Z, G1, 10) and P.Get(Z) == nil, "a confirmation for an unknown identity leaves no data")
    check(P.Accept(makeRecord(A, 1, { G1, G2 }, "Ann")) == "updated", "record accepted")
    check(holderId(G1) == A and state(G1) == "listed", "a listed character is trusted before any confirmation")
    check(P.Get(A).id == A, "a shared person carries its identity ID")
    check(P.Accept(makeRecord(A, 1, { G1, G2 }, "Ann")) == "stale", "same revision is stale")
    check(P.Nickname(A) == "Ann", "the player's own nickname")

    check(not P.Confirm(A, G3, 10), "a character the record does not list is not confirmed")
    check(P.Confirm(A, G2, 10) and state(G2) == "confirmed", "listed character confirmed")

    check(P.Accept(makeRecord(B, 1, { G2 }, "Bob")) == "forgotten" and holderId(G2) == A and P.Get(B) == nil,
        "a character another identity holds is not taken by a later record, which isn't kept with nothing left to it")
    P.Confirm(B, G2, 10)
    check(P.Accept(makeRecord(B, 1, { G2 }, "Bob")) == "updated" and holderId(G2) == B and P.Get(A).chars[G2] == nil,
        "a confirmation waiting for that record moves the character when it arrives again; the other identity no longer has it")

    P.Accept(makeRecord(A, 2, { G2, G3 }, "Ann"))
    check(P.Get(A).chars[G1] == nil and not P.Exists(G1), "a character dropped from the record is gone")
    check(P.Get(A).chars[G2] == nil, "a new revision does not take back a character another identity holds")
    P.Confirm(A, G3, 10)
    P.Accept(makeRecord(A, 3, { G2, G3 }, "Ann"))
    check(state(G3) == "confirmed", "a confirmed character stays confirmed in a new revision")

    P.Reset()
    check(holderId(G3) == A and holderId(G2) == B, "index rebuilt from saved data")
    P.Forget(A)
    check(not P.Exists(G3) and holderId(G2) == B, "forgetting an identity")

    local C, D = string.rep("c", 64), string.rep("d", 64)
    clock = 30
    P.Confirm(B, G2, 25)
    check(P.Get(B).chars[G2].level == 25 and P.Get(B).chars[G2].lastSeen == 30,
        "a confirmation records the character's level and last seen")
    P.Activity({ [G2] = { level = 20, lastSeen = 29 } })
    check(P.Get(B).chars[G2].level == 25 and P.Get(B).chars[G2].lastSeen == 30, "older activity is ignored")
    P.Activity({ [G2] = { level = 26, lastSeen = 31 } })
    check(P.Get(B).chars[G2].level == 26 and P.Get(B).chars[G2].lastSeen == 31, "newer activity from any source is kept")
    P.Activity({ [G2] = { lastSeen = 32 } })
    check(P.Get(B).chars[G2].level == 26 and P.Get(B).chars[G2].lastSeen == 32, "without a level, the level stays")
    P.Activity({ [G1] = { level = 10, lastSeen = 40 } })
    check(not P.Exists(G1), "activity for an unknown character is ignored")
    P.Accept(makeRecord(B, 2, { G2 }, "Bob"))
    check(P.Get(B).chars[G2].level == 26, "a new revision keeps the character's activity")
    local changeCount = #ns.AutomaticChanges.List()
    clock = 40
    check(P.Confirm(B, G2, 27) and P.Get(B).chars[G2].level == 27 and P.Get(B).chars[G2].lastSeen == 40
        and state(G2) == "confirmed" and P.Get(B).chars[G2].name == "N1" and #ns.AutomaticChanges.List() == changeCount,
        "a confirmed character's next confirmation only updates its activity")

    P.Accept(makeRecord(C, 1, { G5 }))
    check(P.Accept(makeRecord(D, 1, { G5 })) == "forgotten" and holderId(G5) == C,
        "listed by two records: the first one keeps it")
    P.Confirm(D, G5, 10)
    P.Accept(makeRecord(D, 1, { G5 }))
    check(holderId(G5) == D and state(G5) == "confirmed" and P.Get(C) == nil and ns.data.forgotten[C] == nil,
        "a confirmation takes a character the identity never held; the one left without characters goes, its revision not held as forgotten")
    check(indexMatchesSavedData({ G1, G2, G3, G4, G5 }), "index kept up to date: shared identities")
end

-- People: a main held by another identity ------------------------------------------------------------

fresh()
do
    local P, R = ns.People, ns.Resolver
    local A, B, C = string.rep("a", 64), string.rep("b", 64), string.rep("c", 64)
    P.Accept(makeRecord(A, 1, { G1, G2 }))
    P.Accept(makeRecord(B, 1, { G3, G1 }))
    P.Confirm(B, G1, 10)
    check(holderId(G1) == B and P.Nickname(A) == "N1" and R.Resolve(G2) ~= nil,
        "an identity whose main another identity confirmed keeps its name and its other characters")

    P.Accept(makeRecord(C, 1, { G2, G4 }))
    check(holderId(G2) == A and P.Nickname(C) == "N1" and R.Resolve(G4) ~= nil,
        "a record whose main another identity holds still gives a name")
end

-- People: my note ------------------------------------------------------------------------------------------

fresh()
do
    local P = ns.People
    local manual = P.Create(G1, INFO)
    check(P.SetNote(manual, "  line one\nline two  \n\n") and P.Get(manual).note == "line one\nline two",
        "a note keeps its lines, without the spaces and empty lines around it")
    check(not P.SetNote(manual, string.rep("x", P.NOTE_MAX_LENGTH + 1)) and P.Get(manual).note == "line one\nline two",
        "a note over the limit is refused")
    check(P.SetNote(manual, " ") and P.Get(manual).note == nil, "an empty note removes it")
    check(not P.SetNote("M999", "x"), "no note for an unknown person")
end

-- People: a confirmation of a character in my manual identity ------------------------------------------

fresh()
do
    local P = ns.People
    local A, B = string.rep("a", 64), string.rep("b", 64)
    P.Accept(makeRecord(A, 1, { G1, G2 }))
    P.Accept(makeRecord(B, 1, { G3, G1 }))
    P.Accept(makeRecord(A, 2, { G2 }))
    local manual = P.Create(G1, INFO)
    P.AddCharacter(manual, G4, INFO)
    P.Rename(manual, "Tanky")
    P.SetNote(B, "Healer")
    P.SetNote(manual, "  Tanks on Thursdays\n")
    check(P.Confirm(B, G1, 10) and holderId(G1) == B and state(G1) == "confirmed", "the confirmed character moves to its player")
    check(P.Get(B).note == "Healer\nTanks on Thursdays", "my note on the merged identity is added below the player's")
    check(P.Get(manual) == nil and holderId(G4) == B and state(G4) == "added" and P.Get(B).customNickname == "Tanky",
        "my manual identity holding it merges into that player")
    local merge = ns.AutomaticChanges.List()[1]
    check(merge.kind == "merged" and merge.from.id == manual and merge.to.id == B and count(merge.chars) == 2,
        "a merge from a confirmation is an automatic change too")
    check(indexMatchesSavedData({ G1, G2, G3, G4 }), "index kept up to date: confirmation merge")
end

-- People: change notifications ------------------------------------------------------------------------

fresh()
do
    local P = ns.People
    local A = string.rep("a", 64)
    local changes = 0
    P.OnChanged(function() changes = changes + 1 end)
    P.Confirm(A, G1, 10)
    check(changes == 0, "a confirmation waiting for its record changes nothing")
    P.Accept(makeRecord(A, 1, { G1, G2 }))
    check(changes == 1, "a record stored, with the confirmation waiting for it: one notification")
    P.Accept(makeRecord(A, 1, { G1, G2 }))
    check(changes == 1, "a stale record: none")
    local manual = P.Create(G3, INFO)
    P.Rename(manual, "Tanky")
    P.Activity({ [G1] = { level = 11, lastSeen = 100 } })
    check(changes == 4, "each change of mine and each activity notified once")
    P.Accept(makeRecord(A, 2, { G1, G2, G3 }))
    check(changes == 5 and P.Get(manual) == nil, "a record merging my manual person: one notification")
end

-- People: a confirmation before the record listing the character ----------------------------------------

fresh()
do
    local P = ns.People
    local A, B = string.rep("a", 64), string.rep("b", 64)
    P.Accept(makeRecord(A, 1, { G1 }))
    check(not P.Confirm(A, G2, 12) and not P.Exists(G2), "a new character's confirmation waits for the record")
    P.Accept(makeRecord(A, 2, { G1, G2 }))
    check(state(G2) == "confirmed" and select(2, P.Find(G2)).level == 12, "it applies when the revision listing it arrives")

    check(not P.Confirm(B, G3, 5) and P.Get(B) == nil, "a confirmation for an identity not received yet waits")
    P.Accept(makeRecord(B, 1, { G3 }))
    check(state(G3) == "confirmed", "it applies when the identity's first record arrives")
end

-- People: a player who unlinks every character ---------------------------------------------------------

fresh()
do
    local P = ns.People
    local A = string.rep("a", 64)
    local empty = { v = ns.Record.VERSION, id = A, rev = 2, chars = {}, guild = { consent = true } }
    check(ns.Record.Validate(empty), "a record without characters is valid")
    check(not ns.Record.Validate({ v = ns.Record.VERSION, id = A, rev = 2, main = G1, chars = {}, guild = { consent = true } }),
        "a main without characters refused")

    P.Accept(makeRecord(A, 1, { G1, G2 }, "Ann"))
    P.AddCharacter(A, G3, INFO)
    P.Rename(A, "Annie")
    check(P.Accept(empty) == "forgotten", "a revision without characters forgets the person")
    check(P.Get(A) == nil and not P.Exists(G1) and not P.Exists(G3),
        "its characters, my nickname and my added alts are gone")
    check(P.Accept(makeRecord(A, 1, { G1, G2 }, "Ann")) == "stale" and P.Get(A) == nil,
        "an older copy relayed later does not bring the person back")
    check(P.Accept(makeRecord(A, 3, { G1 }, "Ann")) == "updated" and holderId(G1) == A and ns.data.forgotten[A] == nil,
        "a newer revision with characters brings the player back")
end

-- People: manual persons and added characters ---------------------------------------------------------

fresh()
do
    local P = ns.People
    local A = string.rep("a", 64)
    P.Accept(makeRecord(A, 1, { G1 }, "Ann"))

    local BOB = { name = "Bob Main", ruleset = NORMAL, classID = WARRIOR }
    clock = 2
    local m1 = P.Create(G2, { name = "Bob Main", ruleset = NORMAL, classID = WARRIOR, level = 30 })
    check(select(2, P.Find(G2)).level == 30 and select(2, P.Find(G2)).lastSeen == 2,
        "a character I can see when I add it gets its level and last seen")
    check(m1 == "M1" and holderId(G2) == m1 and state(G2) == "added", "manual person created from its first character")
    check(P.Get(m1).id == m1, "a manual person carries its ID")
    check(P.Get(m1).main == G2 and P.Nickname(m1) == "Bob Main", "first character is the main and gives the nickname")
    check(select(2, P.Create(G1, BOB)) == "taken", "a listed character cannot start a manual person")
    check(select(2, P.Create(G2, BOB)) == "taken", "a character of a manual person cannot start another one")
    check(select(2, P.Create("nope", BOB)) == "guid", "invalid GUID refused")

    check(P.AddCharacter(m1, G4, INFO) and holderId(G4) == m1, "character added to a manual person")
    check(select(2, P.AddCharacter(m1, G1, INFO)) == "taken", "a listed character cannot be added elsewhere")
    check(select(2, P.AddCharacter(m1, G4, INFO)) == "taken", "a character already added cannot be added again")
    check(not P.Confirm(m1, G4, 10), "a manual person's character is never confirmed")

    check(P.Rename(m1, "Bobby") and P.Nickname(m1) == "Bobby", "my nickname for a manual person")
    check(P.IdentityNickname(m1) == "Bob Main", "under my nickname, the identity's own is still the main's name")
    check(P.Rename(m1, nil) and P.Nickname(m1) == "Bob Main", "mine removed: back to the main's name")
    check(select(2, P.Rename(m1, "x")) == "short", "short nickname refused")
    check(P.Rename(A, "Annie") and P.Nickname(A) == "Annie", "my nickname for a shared person")
    check(P.IdentityNickname(A) == "Ann", "under my nickname, the identity's own is still the player's")
    check(P.Rename(A, nil) and P.Nickname(A) == "Ann", "mine removed: back to the player's own")

    check(P.SetMain(m1, G4) and P.Nickname(m1) == "Tank Bob", "main changed")
    check(select(2, P.SetMain(m1, G3)) == "character", "main must be one of the person's characters")
    check(select(2, P.SetMain(A, G1)) == "shared", "a shared identity's main is the player's own")

    check(select(2, P.RemoveCharacter(m1, G4)) == "main", "a manual person's main cannot be removed")
    P.SetMain(m1, G2)
    check(P.RemoveCharacter(m1, G4) and not P.Exists(G4), "another character of a manual person removed")
    check(P.AddCharacter(A, G3, INFO) and holderId(G3) == A and state(G3) == "added", "alt added to a shared identity")
    check(select(2, P.RemoveCharacter(A, G1)) == "character", "a listed character cannot be removed by me")
    check(select(2, P.RemoveCharacter(m1, G2)) == "main", "a manual person's last character is its main: refused")
    P.Forget(m1)
    check(P.Get(m1) == nil and not P.Exists(G2), "forgetting the manual person removes it")

    P.Accept(makeRecord(A, 2, { G1, G3 }, "Ann"))
    check(state(G3) == "listed", "an alt I added that the player now lists becomes listed")
    P.Confirm(A, G3, 10)
    check(state(G3) == "confirmed", "then confirmed by its own message")

    local B, C, D = string.rep("b", 64), string.rep("c", 64), string.rep("d", 64)
    local G6, G7 = "Player-70-0000000F", "Player-70-00000010"
    local m3 = P.Create(G4, INFO)
    P.AddCharacter(m3, G6, INFO)
    P.Rename(m3, "Tanky")
    P.Accept(makeRecord(B, 1, { G4 }))
    check(holderId(G4) == B and state(G4) == "listed", "a manual person's character listed by its player")
    check(holderId(G6) == B and state(G6) == "added", "the manual person's other characters merge as added ones")
    check(P.Get(m3) == nil, "the merged manual person is removed")
    check(P.Get(B).customNickname == "Tanky", "my nickname for the manual person moves to the shared person")

    local m4 = P.Create(G5, INFO)
    P.Rename(m4, "Other")
    P.Accept(makeRecord(C, 1, { G2 }, "Cee"))
    P.Rename(C, "Mine")
    P.Accept(makeRecord(C, 2, { G2, G5 }, "Cee"))
    check(P.Get(C).customNickname == "Mine" and P.Get(m4) == nil, "an existing nickname of mine is kept")

    P.AddCharacter(A, G7, INFO)
    P.Accept(makeRecord(D, 1, { G7 }))
    check(holderId(G7) == D and holderId(G3) == A, "an alt I added to another player's identity moves alone")

    local E = string.rep("e", 64)
    local G8, G9, G10 = "Player-70-00000011", "Player-70-00000012", "Player-70-00000013"
    local m5 = P.Create(G8, INFO)
    P.AddCharacter(m5, G9, INFO)
    P.Rename(m5, "First")
    local m6 = P.Create(G10, INFO)
    P.Rename(m6, "Second")
    P.Accept(makeRecord(E, 1, { G8, G9, G10 }))
    check(P.Get(m5) == nil and P.Get(m6) == nil, "a record listing characters of two manual identities merges both")
    check(state(G8) == "listed" and state(G9) == "listed" and state(G10) == "listed",
        "every character the record lists is listed, two of them from the same manual identity")
    local nickname = P.Get(E).customNickname
    check(nickname == "First" or nickname == "Second", "my nickname comes from one of the merged identities")
    check(indexMatchesSavedData({ G1, G2, G3, G4, G5, G6, G7, G8, G9, G10 }),
        "index kept up to date: manual identities, added alts, merges")

    P.Reset()
    check(holderId(G3) == A and holderId(G4) == B, "index rebuilt from saved data")
end

-- Automatic changes -------------------------------------------------------------------------------------------

fresh()
do
    local P, AC = ns.People, ns.AutomaticChanges
    local A, B, C, D = string.rep("a", 64), string.rep("b", 64), string.rep("c", 64), string.rep("d", 64)
    local G6, G7, G8 = "Player-70-0000000F", "Player-70-00000010", "Player-70-00000011"
    local function latest() return AC.List()[1] end

    P.Accept(makeRecord(A, 1, { G1, G2, G3 }, "Ann"))
    check(#AC.List() == 0, "a first record changes nothing of mine")

    clock = 5
    local manual = P.Create(G4, INFO)
    P.AddCharacter(manual, G5, INFO)
    P.Rename(manual, "Tanky")
    P.Accept(makeRecord(B, 1, { G4 }, "Bob"))
    local change = latest()
    check(change.kind == "merged" and change.time == 5 and change.read == false, "merge logged, unread")
    check(change.from.id == manual and change.from.customNickname == "Tanky" and change.from.nickname == "Tank Bob"
        and change.from.main == G4, "the manual identity as it was")
    check(change.to.id == B and change.to.nickname == "Bob" and change.to.customNickname == nil,
        "the player's identity as it was, before my nickname moved to it")
    check(count(change.chars) == 2 and change.chars[G5].name == "Tank Bob" and change.chars[G5].state == "added",
        "every character of the manual identity")
    check(change.chars[G4].stateAfter == "listed" and change.chars[G5].stateAfter == "added",
        "a merged character's state after: declared by the player, or still mine")
    check(change.toChars and next(change.toChars) == nil, "a new identity had no character before the merge")

    P.AddCharacter(A, G6, INFO)
    P.Accept(makeRecord(C, 1, { G6 }, "Cee"))
    change = latest()
    check(change.kind == "moved" and change.from.id == A and change.from.nickname == "Ann" and change.to.id == C
        and count(change.chars) == 1 and change.chars[G6].state == "added", "an alt I added moving away logged")
    check(change.chars[G6].stateAfter == "listed", "the moved alt is declared by its player after the move")

    local before = #AC.List()
    P.Accept(makeRecord(D, 1, { G7, G1 }, "Dee"))
    check(#AC.List() == before, "a character another player keeps logs nothing")
    P.Confirm(D, G1, 10)
    change = latest()
    check(change.kind == "taken" and change.from.id == A and change.from.main == G1 and change.to.id == D
        and change.chars[G1].state == "listed", "a listed character taken by a confirmation logged, with the main it was")
    check(change.chars[G1].stateAfter == "confirmed" and change.toChars[G7] and change.toChars[G7].state == "listed"
        and change.toChars[G1] == nil, "taken: confirmed after, and the characters the identity already had")

    P.Rename(A, "Annie")
    before = #AC.List()
    P.Accept(makeRecord(A, 2, { G2 }, "Anna"))
    check(#AC.List() == before and not P.Exists(G3), "a character the player removed leaves, silently")

    P.AddCharacter(A, G8, INFO)
    P.Accept({ v = ns.Record.VERSION, id = A, rev = 4, chars = {}, guild = { consent = true } })
    check(#AC.List() == before and P.Get(A) == nil, "an identity whose player unlinked every character is forgotten, silently")

    check(AC.UnreadCount() == before, "every change unread")
    AC.MarkRead(latest())
    check(latest().read and AC.UnreadCount() == before - 1, "a change marked read")

    for i = 1, 105 do
        clock = 100 + i
        AC.BeginOperation(P.Get(D))
        AC.Record("moved", P.Get(B), P.Get(D), {})
        AC.EndOperation()
    end
    check(#AC.List() == 100 and AC.List()[1].time == 205 and AC.List()[100].time == 106,
        "only the 100 most recent changes kept, most recent first")
end

-- Automatic changes: one revision, several changes ------------------------------------------------------------

fresh()
do
    local P, AC = ns.People, ns.AutomaticChanges
    local A, B, C = string.rep("a", 64), string.rep("b", 64), string.rep("c", 64)
    P.Accept(makeRecord(A, 1, { G1 }, "Ann"))
    P.Accept(makeRecord(B, 1, { G2, G3 }, "Bob"))
    P.AddCharacter(A, G4, INFO)
    P.Accept(makeRecord(B, 2, { G2, G4 }, "Bobby"))
    local moved = AC.List()[1]
    check(#AC.List() == 1 and moved.kind == "moved" and moved.chars[G4] ~= nil,
        "a revision removing one character and taking my alt logs only the alt")
    check(moved.from.id == A and moved.to.nickname == "Bobby", "moved shows the identity the alt joins")
    check(count(moved.toChars) == 1 and moved.toChars[G2] and moved.chars[G4].stateAfter == "listed",
        "already there: the identity's characters after the removed ones left")

    P.Accept(makeRecord(C, 1, { G5 }, "Cee"))
    check(not P.Confirm(B, G5, 10), "a confirmation of a character the record does not list yet waits")
    P.Accept(makeRecord(B, 3, { G2, G4, G5 }, "Bobby"))
    local taken = AC.List()[1]
    check(taken.kind == "taken" and taken.from.id == C and taken.to.id == B and taken.chars[G5].state == "listed",
        "a waiting confirmation applied by the revision logs the character taken")
end

-- People: newer revisions and the secondary key ----------------------------------------------------------------

fresh()
do
    local P = ns.People
    local A, B = string.rep("a", 64), string.rep("b", 64)
    check(ns.Record.IsId(A) and not ns.Record.IsId(string.rep("A", 64)) and not ns.Record.IsId("M1"),
        "identity IDs are 64 lowercase hex characters")
    check(P.IsNewer(A, 1), "an identity not held yet is new")
    P.Accept(makeRecord(A, 2, { G1, G2 }))
    check(not P.IsNewer(A, 2) and not P.IsNewer(A, 1) and P.IsNewer(A, 3), "only a later revision is newer")
    P.Accept({ v = ns.Record.VERSION, id = B, rev = 4, chars = {}, guild = { consent = true } })
    check(not P.IsNewer(B, 4) and P.IsNewer(B, 5), "a forgotten identity is newer only past the revision that forgot it")

    check(P.FindConfirmedByName("N1", NORMAL) == nil, "a listed character is not found by name")
    P.Confirm(A, G1, 10)
    check(P.FindConfirmedByName("N1", NORMAL) == P.Get(A), "a confirmed character found by whole name and ruleset")
    check(P.FindConfirmedByName("N1", PVP) == nil, "the same name in another ruleset is another character")
end

-- People: lookups for the commands ---------------------------------------------------------------------------

fresh()
do
    local P = ns.People
    local A, B, C = string.rep("a", 64), string.rep("b", 64), string.rep("c", 64)
    P.Accept(makeRecord(A, 1, { G1 }))
    P.Accept(makeRecord(B, 1, { G2 }))
    P.Accept(makeRecord(C, 1, { G3 }))
    P.Activity({ [G1] = { level = 10, lastSeen = 100 }, [G2] = { level = 10, lastSeen = 300 } })
    local recent = P.MostRecentIds(2)
    check(#recent == 2 and recent[1] == B and recent[2] == A, "the most recently seen people first, cut to the count")
    check(P.MostRecentIds(10)[3] == C, "a person never seen comes last")

    P.Accept(makeRecord(B, 2, { G2, G4 }))
    check(P.FindByCharacterName("n2")[1] == P.Get(B) and #P.FindByCharacterName("N2") == 1,
        "a person found by a character's whole name, letter case ignored")
    check(#P.FindByCharacterName("N1") == 3 and #P.FindByCharacterName("Nobody") == 0,
        "every person with a character of that name")
end

-- People: relationships ----------------------------------------------------------------------------------------

fresh()
do
    local P = ns.People
    local A = string.rep("a", 64)
    local ME1, ME2 = "Player-70-000000F1", "Player-70-000000F2"
    P.Accept(makeRecord(A, 1, { G1, G2, G3 }))
    P.Confirm(A, G1, 10)
    P.Confirm(A, G2, 10)
    local function character(guid) return select(2, P.Find(guid)) end

    P.UpdateGuildMembers(7, { [G1] = true, [G3] = true })
    check(character(G1).guild == 7 and character(G3).guild == 7, "a roster sets the guild of any character I hold")
    P.UpdateGuildMembers(7, { [G2] = true })
    check(character(G1).guild == nil and character(G2).guild == 7, "a character no longer in the roster loses it")
    P.UpdateGuildMembers(8, {})
    check(character(G2).guild == 7, "another guild's roster leaves it")
    P.SetGuild(G1, 8)
    check(character(G1).guild == 8, "a character's guild set from an announcement")
    P.SetGuild(G4, 8)
    check(not P.Exists(G4), "a character I do not hold gets nothing")

    P.UpdateFriends(ME1, { [G1] = true, [G3] = true })
    P.SetFriendOf(G1, ME2)
    check(character(G1).friendOf[ME1] and character(G1).friendOf[ME2] and character(G3).friendOf[ME1],
        "friendOf kept per character of mine, on any character I hold")
    P.UpdateFriends(ME1, { [G1] = true })
    P.UpdateFriends(ME1, {})
    check(character(G1).friendOf[ME1] == nil and character(G1).friendOf[ME2], "each of my characters writes only its own entry")
    P.UpdateFriends(ME2, {})
    check(character(G1).friendOf == nil, "no friendOf once no character of mine has it as a friend")

    P.UpdateBnetFriends({ [G1] = "Ann#1" }, { ["Ann#1"] = true })
    check(character(G1).bnetFriend == "Ann#1", "a character a Battle.net friend plays gets their BattleTag")
    P.UpdateBnetFriends({}, { ["Ann#1"] = true })
    check(character(G1).bnetFriend == "Ann#1", "it keeps it while the friend is offline")
    P.UpdateBnetFriends({}, {})
    check(character(G1).bnetFriend == nil, "it loses it once the BattleTag is no longer in the list")

    P.SetWhisperedAt(G1, 40)
    P.SetWhisperedAt(G1, 45)
    check(character(G1).whisperedAt == 45, "whisperedAt keeps the last whisper")
    P.SetWhisperedAt(G4, 45)
    check(not P.Exists(G4), "a character I do not hold gets no whisperedAt")

    local B = string.rep("b", 64)
    P.UpdateGuildMembers(7, { [G3] = true })
    P.Confirm(B, G3, 10)
    P.Accept(makeRecord(B, 1, { G3 }))
    check(holderId(G3) == B and character(G3).guild == 7, "a character taken by another identity keeps what I saw of it")

    local C = string.rep("c", 64)
    clock = 50
    P.AddCharacter(A, G4, { name = "Seen Alt", ruleset = NORMAL, classID = ROGUE, level = 33 })
    clock = 60
    P.Accept(makeRecord(C, 1, { G4 }))
    check(holderId(G4) == C and state(G4) == "listed" and character(G4).level == 33 and character(G4).lastSeen == 50,
        "an alt I added, moving to the player who lists it, keeps its level and last seen")
end

-- Identity: guilds and revision changes ------------------------------------------------------------------------

fresh()
do
    local I = ns.Identity
    I.EnsureKeys()
    I.Refresh(G1, "Me Myself", PVP, PRIEST, nil, 10)
    check(I.Ruleset(G1) == PVP and I.Ruleset(G2) == nil, "my character's ruleset")
    I.SetGuild(G1, 7)
    check(I.HasCharacterInGuild(7, PVP) and not I.HasCharacterInGuild(8, PVP) and I.Revision() == 1,
        "my character's guild, outside the record")
    check(not I.HasCharacterInGuild(7, NORMAL), "the same club ID in another ruleset is another guild")
    I.SetGuild(G1, nil)
    check(not I.HasCharacterInGuild(7, PVP), "a guild left")
    I.LoggedIn(G1)
    I.GuildJoined(G1, nil)
    check(I.JoinedGuildSinceLogin(G1), "a guild joined since the login")
    I.SetGuild(G1, 9)
    check(I.HasCharacterInGuild(9, PVP) and I.JoinedGuildSinceLogin(G1), "its club ID, from the roster, keeps the join")
    I.SetGuild(G1, 10)
    check(not I.JoinedGuildSinceLogin(G1), "another guild's roster has no join time")
    I.SetGuild(G1, nil)

    local changes = 0
    I.OnRevisionChanged(function() changes = changes + 1 end)
    I.Link(G1)
    I.SetNickname("Yann")
    I.SetNickname("Yann")
    check(changes == 2, "each change of revision notified once")
    local otherChanges = 0
    I.OnRevisionChanged(function() otherChanges = otherChanges + 1 end)
    I.SetNickname(nil)
    check(changes == 3 and otherChanges == 1, "every listener notified")

    I.Refresh(G2, "Never Linked", PVP, MAGE, nil, 10)
    I.Unlink(G2)
    check(I.AnnouncedRevision(G2) == nil, "a character never linked announces nothing")
    check(I.AnnouncedRevision(G1) == I.Revision(), "a linked character announces the current revision")
    check(not I.IsRemoved(G2), "a character never linked declares nothing either")
    I.Unlink(G1)
    check(I.AnnouncedRevision(G1) == nil and I.IsRemoved(G1) and ns.data.identity.chars[G1].removedAt == serverTime,
        "an unlinked character announces nothing, it declares no identity, from its removal time")
    I.Link(G1)
    check(I.AnnouncedRevision(G1) == I.Revision() and not I.IsRemoved(G1),
        "linked again, it announces the current revision")

    local revisionBefore = I.Revision()
    I.GuildScopeChanged()
    check(I.Revision() == revisionBefore + 1, "a change of the Guild scope is a new revision")
end

-- Resolver ---------------------------------------------------------------------------------------------------

fresh()
do
    local I, P, R = ns.Identity, ns.People, ns.Resolver
    I.EnsureKeys()
    I.Refresh(G1, "Me Myself", NORMAL, PRIEST, nil, 10)
    I.Link(G1)
    I.SetNickname("Yann")

    local A = string.rep("c", 64)
    P.Accept(makeRecord(A, 1, { G2 }, "Ann"))
    P.Confirm(A, G2, 10)
    P.AddCharacter(A, G3, INFO)
    P.Create(G4, INFO)

    local r = R.Resolve(G1)
    check(r.mine and r.nickname == "Yann", "own linked character")
    r = R.Resolve(G2)
    check(r.shared and r.state == "confirmed" and r.nickname == "Ann", "confirmed character of a shared identity")
    r = R.Resolve(G3)
    check(r.shared and r.state == "added" and r.nickname == "Ann", "alt added to a shared identity")
    r = R.Resolve(G4)
    check(not r.shared and r.state == "added" and r.nickname == "Tank Bob", "manual person, main's name as nickname")
    check(R.Resolve(G5) == nil, "unknown character")

end

-- Characters declaring no identity --------------------------------------------------------------------------

fresh()
do
    local P, AC = ns.People, ns.AutomaticChanges
    local A, B = string.rep("a", 64), string.rep("b", 64)
    P.Accept(makeRecord(A, 1, { G1, G2 }, "Ann"))
    P.Confirm(A, G1, 10)
    P.AddCharacter(A, G3, INFO)
    local before = #AC.List()

    clock = 500
    P.DeclaredNoIdentity(G2)
    check(not P.Exists(G2) and P.Get(A) ~= nil and #AC.List() == before,
        "a listed character declaring no identity leaves its identity, silently")
    clock = 600
    P.DeclaredNoIdentity(G2)
    check(ns.data.noIdentity[G2] == 600, "the time of its last declaration is kept")
    P.DeclaredNoIdentity(G3)
    check(P.Exists(G3), "a character I added stays")
    P.Accept(makeRecord(A, 2, { G1, G2 }, "Ann"))
    check(not P.Exists(G2), "a record listing it again leaves it out")
    P.Accept(makeRecord(A, 3, { G1, G2 }, "Ann"), false, { [G1] = true })
    check(not P.Exists(G2), "even from my guild, when its roster doesn't list it")
    P.Accept(makeRecord(A, 4, { G1, G2 }, "Ann"), false, { [G1] = true, [G2] = true })
    check(state(G2) == "listed" and ns.data.noIdentity[G2] == 600,
        "from my guild, a character its roster lists is listed again; its declaration stays until it confirms one")
    P.Accept(makeRecord(A, 5, { G1 }, "Ann"))
    P.DeclaredNoIdentity(G1)
    check(P.Get(A) == nil and not P.Exists(G3) and #AC.List() == before,
        "an identity left without the player's characters is forgotten, my added alt with it, silently")
    check(not P.IsNewer(A, 5) and P.IsNewer(A, 6), "older copies of it are stale")
    check(P.Accept(makeRecord(A, 6, { G1, G2 }, "Ann")) == "forgotten" and P.Get(A) == nil,
        "a revision whose characters all declared no identity stores nothing")

    P.Accept(makeRecord(B, 1, { G4 }, "Bob"))
    P.DeclaredNoIdentity(G4)
    P.Confirm(B, G4, 12)
    P.Accept(makeRecord(B, 2, { G4 }, "Bob"))
    check(P.Get(B) and P.Get(B).chars[G4] and P.Get(B).chars[G4].state == "confirmed",
        "a character confirming an identity again is stored again")
end

-- When a person last changed --------------------------------------------------------------------------------

fresh()
do
    local P = ns.People
    local A = string.rep("a", 64)
    clock = 1000
    local manual = P.Create(G1, INFO)
    check(P.Get(manual).updatedAt == 1000, "a person I create is dated")
    clock = 1100
    P.Rename(manual, "Tanky")
    check(P.Get(manual).updatedAt == 1100, "so is each of my changes to it")
    clock = 1200
    P.Accept(makeRecord(A, 1, { G2, G3 }, "Ann"))
    check(P.Get(A).updatedAt == 1200, "a record accepted dates the person")
    clock = 1300
    P.Confirm(A, G2, 10)
    check(P.Get(A).updatedAt == 1300, "so does an announcement from one of its characters")
    clock = 1400
    P.DeclaredNoIdentity(G3)
    check(P.Get(A).updatedAt == 1400, "and a character declaring no identity")
    clock = 1500
    P.DeclaredNoIdentity(G2)
    check(ns.data.forgotten[A].rev == 1 and ns.data.forgotten[A].at == 1500, "a forgotten identity keeps when it was forgotten")
end

-- A confirmation by a GUID the sender gave (a guild invite request): only for the character of that name.
fresh()
do
    local P = ns.People
    local A = string.rep("a", 64)
    P.Accept(makeRecord(A, 1, { G1, G2 }))
    check(not P.Confirm(A, G2, 10, "Someone Else") and state(G2) == "listed",
        "a GUID given under another name than the record's confirms nothing")
    check(P.Confirm(A, G2, 10, "N2") and state(G2) == "confirmed", "under the record's name, it confirms")
    P.Confirm(A, G3, 12, "Someone Else")
    P.Confirm(A, G4, 12, "N4")
    P.Accept(makeRecord(A, 2, { G1, G2, G3, G4 }))
    check(state(G3) == "listed" and state(G4) == "confirmed",
        "waiting for the record that lists it, the same: confirmed only under the record's name")

    -- Another player's record lists G1, one of A's characters, under its own sender's name.
    local B = string.rep("b", 64)
    local cheat = makeRecord(B, 1, { G5, G1 })
    cheat.chars[G1].name = "Cheat Name"
    P.Accept(cheat)
    P.Confirm(A, G1, 10)
    check(not P.Confirm(B, G1, 10, "Cheat Name") and holderId(G1) == A,
        "a GUID given never takes a character another identity holds, whatever the record lists")
    local G6 = "Player-70-0000000F"
    P.Confirm(B, G6, 10, "N3")
    local cheatAgain = makeRecord(B, 2, { G5, G6 })
    cheatAgain.chars[G6].name = "N3"
    P.Confirm(A, G6, 12)
    P.Accept(makeRecord(A, 3, { G1, G2, G3, G4, G6 }))
    P.Accept(cheatAgain)
    check(holderId(G6) == A, "nor once the record that lists it arrives")
end

-- Records of a guild's members --------------------------------------------------------------------------

fresh()
do
    local P = ns.People
    local A, B = string.rep("a", 64), string.rep("b", 64)
    local function character(guid) return select(2, P.Find(guid)) end
    -- G1 the main, outside the guild; G2 the guild main; G3 an alt the guild's rule adds.
    local function guildRecord(sig)
        local record = makeRecord(A, 2, { G1, G2, G3 })
        record.guild.id, record.guild.main, record.guild.forced = 7, G2, { [G3] = true }
        record.sig = sig
        return record
    end

    P.SetCurrentGuild(7)
    P.Accept(guildRecord("s1"))
    check(P.Get(A).main == G2 and P.IdentityNickname(A) == "N2", "a guild's members show the person under its guild main")
    local general = makeRecord(A, 2, { G1, G2 })
    general.sig = "s2"
    local guildOnly = guildRecord("s3")
    guildOnly.main, guildOnly.nickname = nil, nil
    check(not P.ReplacesHeld(general) and not P.ReplacesHeld(guildOnly),
        "at the revision I hold, a record covering less doesn't replace mine: without my guild's entry, without the general part")
    check(not P.ReplacesHeld(makeRecord(A, 3, { G1 })), "a newer revision is no replacement, it is newer")
    P.SetCurrentGuild(8)
    check(P.Get(A).main == G1 and P.IdentityNickname(A) == "N1", "in another guild, the person is shown under the record's own main")
    P.SetCurrentGuild(7)
    check(P.Get(A).main == G2, "and under the guild main again back in that guild")

    P.UpdateGuildMembers(7, { [G1] = true, [G2] = true, [G3] = true })
    check(state(G3) == "listed", "a character the rule adds is kept while my roster lists it")
    P.UpdateGuildMembers(7, { [G1] = true, [G2] = true })
    check(not P.Exists(G3) and state(G1) == "listed" and character(G2).guild == 7,
        "and forgotten once it no longer does; the others stay")

    local onlyForced = makeRecord(B, 1, { G4 })
    onlyForced.main = nil
    onlyForced.guild.id, onlyForced.guild.main, onlyForced.guild.forced = 7, G4, { [G4] = true }
    P.Accept(onlyForced)
    P.UpdateGuildMembers(7, { [G4] = true })
    P.GuildLeft(7)
    check(P.Get(B) == nil, "leaving the guild forgets what its rule added, and a person left without characters")

    P.UpdateGuildMembers(7, { [G1] = true, [G2] = true })
    local C = string.rep("c", 64)
    local underGuildMain = makeRecord(C, 1, { G5 })
    underGuildMain.chars[G4] = { name = "N9", ruleset = NORMAL, classID = MAGE }
    underGuildMain.guild.id, underGuildMain.guild.main, underGuildMain.guild.forced = 7, G4, { [G4] = true }
    P.Accept(underGuildMain)
    P.UpdateGuildMembers(7, { [G4] = true })
    check(P.Get(C).main == G4, "a person shown under its guild main")
    P.UpdateGuildMembers(7, { [G1] = true, [G2] = true })
    check(not P.Exists(G4) and P.Get(C).main == G5, "its guild main forgotten, it is shown under the record's main again")

    P.MarkOutdated(7)
    check(P.Get(A).outdated and P.IsWanted(A, 2) and not P.IsNewer(A, 2),
        "joining a guild enforcing linking: a record held of a member is wanted again at its revision")
    check(P.Accept(guildRecord("s1")) == "updated" and not P.Get(A).outdated and not P.IsWanted(A, 2),
        "the same revision fetched again replaces it, and it is no longer wanted")
end

-- Players known only through a guild ---------------------------------------------------------------------

fresh()
do
    local P = ns.People
    local D, E, F = string.rep("d", 64), string.rep("e", 64), string.rep("f", 64)
    -- D: passed on by the guild, G1 in it, G2 an alt outside it. E: G3 confirmed, G4 passed on. F: passed on, G5.
    P.Accept(makeRecord(D, 1, { G1, G2 }), true)
    P.Accept(makeRecord(E, 1, { G3 }))
    P.Confirm(E, G3, 10)
    P.Accept(makeRecord(E, 2, { G3, G4 }), true)
    P.Accept(makeRecord(F, 1, { G5 }), true)
    local manual = P.Create("Player-70-0000000F", { name = "Tank", ruleset = NORMAL, classID = MAGE })
    P.UpdateGuildMembers(9, { [G1] = true, [G3] = true, [G4] = true, [G5] = true, ["Player-70-0000000F"] = true })
    check(state(G1) == "relayed" and state(G4) == "relayed", "characters a guild passed on stay while its roster lists them")

    P.UpdateGuildMembers(9, { [G1] = true, [G3] = true, [G4] = true, ["Player-70-0000000F"] = true })
    check(P.Get(F) == nil, "a person known only through the guild goes once the roster no longer lists it")
    check(P.Get(D) and P.Get(E) and P.Get(manual), "the others stay")

    P.GuildLeft(9)
    check(P.Get(D) == nil and not P.Exists(G2), "leaving the guild forgets a person known only through it, alts too")
    check(state(G3) == "confirmed" and state(G4) == "relayed", "a person with a confirmed character stays whole")
    check(P.Get(manual) ~= nil, "a person I created stays")
end

-- Guild settings record ------------------------------------------------------------------------------

fresh()
do
    local GS, I = ns.GuildSettings, ns.Identity
    I.EnsureKeys()
    I.Refresh(G1, "Me Myself", PVP, PRIEST, nil, 10)
    I.Link(G1)
    check(GS.Revision(7) == 0 and GS.Get(7).enable == false and GS.Get(7).enforceLinking == false,
        "a guild without a record has the default settings")
    local record = GS.Change(7, { enable = true, enforceLinking = false }, G1, 1000)
    check(GS.Validate(record) and GS.Verify(record) and GS.Get(7).enable and GS.Revision(7) == 1000,
        "a signed record of the settings verifies and is held")
    check(GS.Change(7, { enable = false, enforceLinking = false }, G1, 900).rev == 1001,
        "a later change is always newer, even with an earlier clock")
    local enforcing = GS.Change(7, { enable = true, enforceLinking = true }, G1, 1100)
    check(GS.Verify(enforcing) and GS.Get(7).enforceLinking, "the setting enforcing linking is signed with the others")
    check(not GS.AcceptsInviteRequests(7) and GS.Get(7).inviteRequests == nil,
        "a record without the invite requests setting: they are off")
    local inviting = GS.Change(7, { enable = true, enforceLinking = true, inviteRequests = true }, G1, 1150)
    check(GS.Verify(inviting) and GS.AcceptsInviteRequests(7), "invite requests turned on are signed with the others")
    local wrongSetting = {}
    for k, v in pairs(inviting) do wrongSetting[k] = v end
    wrongSetting.settings = { enable = true, enforceLinking = true, inviteRequests = "yes" }
    check(not GS.Validate(wrongSetting), "an invite requests setting that isn't a boolean is refused")
    GS.Change(7, { enable = false, enforceLinking = false, inviteRequests = true }, G1, 1160)
    check(not GS.AcceptsInviteRequests(7), "only with Who's Who enabled for the guild")

    local changed = {}
    for k, v in pairs(record) do changed[k] = v end
    changed.settings = { enable = false, enforceLinking = false }
    check(not GS.Verify(changed), "a record changed after signing fails")
    changed.settings = { enable = true, enforceLinking = true }
    check(not GS.Verify(changed), "so does enforcing linking added after signing")
    changed.settings = { enable = true }
    check(not GS.Validate(changed), "a record without the enforcing setting is refused")
    changed.settings, changed.extra = record.settings, 1
    check(GS.Validate(changed) and not GS.Verify(changed),
        "a field a later version adds is kept, and signed: added after signing, it breaks the signature")
    local lowSigner, highSigner = { rev = 5, signer = ("a"):rep(64) }, { rev = 5, signer = ("b"):rep(64) }
    check(GS.IsNewerThan({ rev = 6, signer = ("a"):rep(64) }, highSigner)
        and GS.IsNewerThan(highSigner, lowSigner) and not GS.IsNewerThan(lowSigner, highSigner),
        "a later revision wins, then the greater signer")
end

-- Guild settings from a signer I don't know ----------------------------------------------------------

fresh()
do
    local GS, I, P = ns.GuildSettings, ns.Identity, ns.People
    -- The officer's records, signed with the officer's own identity.
    I.EnsureKeys()
    I.Refresh(G2, "Officer Main", PVP, PRIEST, nil, 10)
    I.Link(G2)
    local officerId = I.Id()
    local enforcing = GS.Change(7, { enable = true, enforceLinking = true }, G2, 2000)
    ns.data.guildSettings = {}
    local plain = GS.Change(7, { enable = true, enforceLinking = false }, G2, 1000)
    ns.data.guildSettings = {}
    local early = GS.Change(7, { enable = true, enforceLinking = false }, G2, 500)
    ns.data.guildSettings = {}
    local latest = GS.Change(7, { enable = true, enforceLinking = true }, G2, 3000)

    -- My account: a linked character, but not the officer's identity.
    fresh()
    I.EnsureKeys()
    I.Refresh(G1, "Me Myself", PVP, PRIEST, nil, 10)
    I.Link(G1)
    check(GS.Accept(early, 3) == "refused",
        "a guild's first settings, signed below the officers and sent by a member I don't trust: refused")
    check(GS.Accept(early, 3, true) == "accepted" and not GS.EnforcesLinking(7),
        "sent by a trusted member (an officer, or who invited me): taken unconfirmed")
    check(GS.Accept(enforcing, 1) == "accepted" and GS.EnforcesLinking(7),
        "signed by an officer in my roster, whoever sent them: taken unconfirmed, the guild's rule is known")
    check(GS.Accept(plain, 1) == "stale", "an earlier unconfirmed one doesn't replace them")
    check(GS.IsWanted(7, 1000) and not GS.IsWanted(7, 2000) and not GS.IsWanted(7, 0),
        "while unconfirmed, any other revision a member announces is wanted")
    P.Accept(makeRecord(officerId, 1, { G2 }))
    P.Confirm(officerId, G2, 10)
    check(GS.Accept(plain, 1) == "accepted" and not GS.EnforcesLinking(7),
        "once the signer can be confirmed, a confirmed one replaces them, whatever its revision")
    check(GS.Accept(enforcing, 1) == "accepted" and GS.Accept(plain, 1) == "stale" and not GS.IsWanted(7, 1000),
        "then they compare by revision as usual")
    check(GS.Accept(latest, nil, true) == "pending",
        "once confirmed, a newer record waits for its signer to be confirmed and in my roster, whoever sent it")
    GS.Joined(7)
    check(GS.Accept(latest, nil, true) == "accepted" and GS.EnforcesLinking(7),
        "joining the guild again, the settings held from before count as first settings: a trusted member's are taken")
end

-- Guild list ---------------------------------------------------------------------------------------

fresh()
do
    local GL, P = ns.GuildList, ns.People
    local A, B, C, D = string.rep("a", 64), string.rep("b", 64), string.rep("c", 64), string.rep("d", 64)
    P.Accept(makeRecord(A, 2, { G1 }, "Ann"))
    P.Confirm(A, G1, 10)
    P.Accept(makeRecord(B, 3, { G2 }, "Bob"))
    local withoutConsent = makeRecord(C, 1, { G3 })
    withoutConsent.guild.consent = false
    P.Accept(withoutConsent)
    P.Confirm(C, G3, 10)
    P.UpdateGuildMembers(7, { [G1] = true, [G2] = true, [G3] = true })
    local entries = GL.Entries(7, NORMAL)
    check(entries[A] == 2 and entries[B] == nil and entries[C] == nil,
        "a guild list holds the consenting identities with a confirmed character in the guild")
    check(next(GL.Entries(7, PVP)) == nil and next(GL.Entries(8, NORMAL)) == nil, "of that guild, in that ruleset")

    local at, hash = GL.Revision(7, NORMAL, 1000)
    check(at == 0 and #hash == 8, "my first list is older than anyone's")
    P.Confirm(B, G2, 10)
    local changedAt, changedHash = GL.Revision(7, NORMAL, 1100)
    check(changedAt == 1100 and changedHash ~= hash and GL.Revision(7, NORMAL, 1200) == 1100,
        "a change of its content gives it the time of the change, kept until the next one")
    GL.ForgetGuild(7)
    check(GL.Revision(7, NORMAL, 1250) == 0, "a guild's list forgotten, my next list of it is a first one again")
    GL.Revision(7, NORMAL, 1260)
    P.Confirm(B, G2, 10)
    GL.Revision(7, NORMAL, 1270)
    GL.Forget()
    check(GL.Revision(7, NORMAL, 1300) == 0, "once forgotten, my next list is a first one again")
    check(GL.IsLater(5, "00", 4, "ff") and GL.IsLater(5, "ab", 5, "aa") and not GL.IsLater(5, "aa", 5, "ab"),
        "a later time wins, then the greater hash")

    local held, unknown = GL.Missing({ [A] = 3, [B] = 3, [C] = 2, [D] = 1 })
    check(#held == 2 and held[1] == A and held[2] == C and #unknown == 1 and unknown[1] == D,
        "another list's newer revisions: of identities I hold, and of ones I don't")
end

-- Guild record format -----------------------------------------------------------------------------------

do
    local GR, Crypto = ns.GuildRecord, ns.Crypto
    local seed = Crypto.FromHex(("11"):rep(32))
    local signer = Crypto.ToHex(Crypto.Ed25519.PublicKey(seed))
    local function sign(record)
        record.sig = Crypto.ToHex(Crypto.Ed25519.Sign(GR.Canonical(record), seed, Crypto.FromHex(signer)))
        return record
    end
    local function guildIdentity()
        return {
            v = GR.VERSION, guild = 22835221, id = "G3f9a1c207b4e5d61", nickname = "Bob", main = G1,
            chars = {
                [G1] = { name = "Bob Stone", ruleset = NORMAL, classID = WARRIOR },
                [G2] = { name = "Bobby Stone", ruleset = NORMAL, classID = MAGE },
            },
            signer = signer, signerGuid = "Player-70-000000FF", rev = 1792000000,
        }
    end

    local record = sign(guildIdentity())
    check(GR.Validate(record) and GR.Verify(record), "a guild identity's record validates and verifies")
    local tampered = guildIdentity()
    tampered.sig, tampered.nickname = record.sig, "Robert"
    check(not GR.Verify(tampered), "a field changed after signing breaks the signature")
    check(GR.Canonical(record) ~= ns.Record.SignedBytes("WWI", record), "signed under its own prefix")

    local later = guildIdentity()
    later.info = { role = "Raid leader" }
    later.chars[G1].info = { role = "Tank" }
    sign(later)
    check(GR.Validate(later) and GR.Verify(later), "fields a later version adds are signed, and verified by this one")

    local shared = sign({
        v = GR.VERSION, guild = 22835221, id = ("ab"):rep(32),
        chars = { [G3] = { name = "Annie Fields", ruleset = NORMAL, classID = PRIEST } },
        signer = signer, signerGuid = "Player-70-000000FF", rev = 1792000000,
    })
    check(GR.Validate(shared), "a record about a shared identity holds its characters")

    local function refusal(change)
        local changed = guildIdentity()
        change(changed)
        changed.sig = record.sig
        return select(2, GR.Validate(changed))
    end
    check(refusal(function(r) r.main = nil end) == "main", "a guild identity with characters needs its main")
    check(refusal(function(r) r.chars, r.main = {}, nil end) == nil, "without characters, a guild identity is removed: no main")
    check(refusal(function(r) r.id = "G3F9A1C207B4E5D61" end) == "id", "a guild identity ID is G and 16 lowercase hex")
    check(refusal(function(r) r.v = GR.VERSION + 1 end) == "version", "a later version is refused")
    check(refusal(function(r) r.chars[G2].classID = 99 end) == "character", "known fields are checked strictly")
    check(refusal(function(r) r.info = { note = ("x"):rep(4097) } end) == "limits", "the limits of the signed bytes apply")
end

-- Guild records applied -----------------------------------------------------------------------------------

fresh()
do
    local P, GR = ns.People, ns.GuildRecord
    local CLUB = 22835221
    local O, A, B, C = string.rep("1", 64), string.rep("a", 64), string.rep("b", 64), string.rep("c", 64)
    local GO, G6, G7, G8 = "Player-70-000000F0", "Player-70-00000016", "Player-70-00000017", "Player-70-00000018"
    local BOB, BOB2 = "G3f9a1c207b4e5d61", "G00000000000000b2"
    local revision = 1792000000
    local function guildRecord(id, guids, main, nickname)
        local chars = {}
        for _, guid in ipairs(guids) do chars[guid] = { name = "Bob Stone", ruleset = NORMAL, classID = WARRIOR } end
        revision = revision + 1
        return { v = GR.VERSION, guild = CLUB, id = id, nickname = nickname, main = main, chars = chars,
            signer = O, signerGuid = GO, rev = revision, sig = ("cd"):rep(64) }
    end

    -- The officer, confirmed.
    P.Accept(makeRecord(O, 1, { GO }))
    check(GR.Accept(guildRecord(BOB, { G1 }, G1), 1) == "refused", "a record whose signer isn't confirmed yet is refused")
    check(GR.Accept(guildRecord(BOB, { G1 }, G1), 3, true) == "refused",
        "sent by a trusted member, one signed below the trusted rank is still refused")
    local vouchedGuid = "Player-70-00000019"
    check(GR.Accept(guildRecord("G00000000000000c3", { vouchedGuid }, vouchedGuid), 1, true) == "accepted"
        and state(vouchedGuid) == "guild", "sent by a trusted member, it needs no confirmed signer")
    P.Confirm(O, GO, 60)
    check(GR.Accept(guildRecord(BOB, { G1 }, G1), 3) == "refused", "so is one signed below the trusted rank")

    local bob = guildRecord(BOB, { G1, G2 }, G1, "Bob")
    check(GR.Accept(bob, 1) == "accepted" and P.Get(BOB).madeByGuild == CLUB and state(G1) == "guild" and state(G2) == "guild"
        and select(2, P.Find(G1)).guild == CLUB and P.Nickname(BOB) == "Bob",
        "a guild identity becomes a person of its own, its characters linked by the guild")
    check(GR.Accept(bob, 1) == "stale", "the same record again is stale")

    -- A link to a shared identity, held before or after the guild's record.
    P.Accept(makeRecord(A, 1, { G3 }))
    GR.Accept(guildRecord(A, { G4 }), 1)
    check(holderId(G4) == A and state(G4) == "guild", "the guild links a character to a member's shared identity")
    P.Accept(makeRecord(A, 2, { G3 }, "Annie"))
    check(state(G4) == "guild", "a new revision of the player's record keeps it")
    P.DeclaredNoIdentity(G4)
    check(state(G4) == "guild", "and a NOID from the character doesn't remove it")
    GR.Accept(guildRecord(B, { G5 }), 1)
    check(not P.Exists(G5), "a link to an identity I don't hold waits")
    P.Accept(makeRecord(B, 1, { G6 }))
    check(holderId(G5) == B and state(G5) == "guild", "and applies once its record arrives")

    -- The player's own record wins.
    P.Accept(makeRecord(C, 1, { G2 }))
    check(holderId(G2) == C and state(G2) == "listed" and holderId(G1) == BOB,
        "a player's record takes the character it lists from a guild identity, the others stay")
    P.Accept(makeRecord(C, 2, { G2, G1 }))
    check(holderId(G1) == C and P.Get(BOB) == nil and #ns.AutomaticChanges.List() == 0,
        "a guild identity left without characters goes, without automatic changes: they weren't my links")
    GR.Accept(guildRecord(A, { G4, G6 }), 1)
    check(holderId(G6) == B, "a character a player's record declares is not linked by the guild")

    -- My own links give way.
    local manual = P.Create(G7, INFO)
    P.AddCharacter(manual, G8, INFO)
    GR.Accept(guildRecord(BOB2, { G7 }, G7, "Bobby"), 1)
    check(P.Get(manual) == nil and holderId(G7) == BOB2 and state(G7) == "guild" and state(G8) == "added"
        and ns.AutomaticChanges.List()[1].kind == "merged",
        "my manual identity holding a character merges into the guild identity")

    -- Two records of the guild linking the same character: the most recent one gets it, in any order.
    local OLD, NEW = "G00000000000000a1", "G00000000000000a2"
    local G9 = "Player-70-00000019"
    local oldRecord = guildRecord(OLD, { G9 }, G9, "Old")
    local newRecord = guildRecord(NEW, { G9 }, G9, "New")
    GR.Accept(newRecord, 1)
    GR.Accept(oldRecord, 1)
    check(holderId(G9) == NEW and P.Get(OLD) == nil, "an older record arriving later doesn't take the character")
    P.Forget(NEW)
    GR.ApplyHeld()
    check(holderId(G9) == NEW and state(G9) == "guild", "a guild identity forgotten comes back from its record at login")
    GR.Accept(guildRecord(NEW, {}), 1)
    check(P.Get(NEW) == nil and holderId(G9) == OLD and P.Nickname(OLD) == "Old",
        "removed, the older record gets the character back")
    GR.Accept(guildRecord(OLD, {}), 1)

    -- A player's record takes a guild identity's main.
    local MAINLESS, D = "G00000000000000a3", string.rep("d", 64)
    local G10, G11 = "Player-70-0000001A", "Player-70-0000001B"
    GR.Accept(guildRecord(MAINLESS, { G10, G11 }, G10), 1)
    P.Accept(makeRecord(D, 1, { G10 }))
    check(holderId(G10) == D and holderId(G11) == MAINLESS and P.Get(MAINLESS).main == G11,
        "a guild identity whose main a player's record takes is shown under its other character")
    GR.ApplyHeld()
    check(P.Get(MAINLESS).main == G11, "and stays so when its record is applied again")
    GR.Accept(guildRecord(MAINLESS, {}), 1)

    -- Changes, the roster and leaving.
    GR.Accept(guildRecord(A, { G6 }), 1)
    check(not P.Exists(G4), "a character the guild's newer record no longer links leaves")
    GR.Accept(guildRecord(A, { G4 }), 1)
    P.UpdateGuildMembers(CLUB, { [G7] = true, [G8] = true, [G3] = true })
    check(not P.Exists(G4) and not P.Exists(G5) and holderId(G7) == BOB2,
        "a character the roster no longer lists loses its guild link")
    GR.Accept(guildRecord(BOB2, {}), 1)
    check(P.Get(BOB2) == nil and not P.Exists(G8), "a guild identity whose record holds no characters goes, my alts with it")
    GR.Accept(guildRecord(BOB, { G1 }, G1), 1)
    P.GuildLeft(CLUB)
    GR.ForgetGuild(CLUB)
    check(P.Get(BOB) == nil and GR.Held(CLUB, A) == nil and holderId(G3) == A,
        "leaving the guild forgets its records and what they linked, not the players' own")
end

-- Guild list hash --------------------------------------------------------------------------------------------------

do
    local GL, Crypto = ns.GuildList, ns.Crypto
    local A, G = string.rep("a", 64), "G00000000000000a1"
    check(GL.Hash({ [A] = 3 }, { [G] = 5 }) == Crypto.ToHex(Crypto.SHA512(A .. ":3|" .. G .. ":5")):sub(1, 8),
        "a list's hash covers its identities, then its guild records after a |")
    check(GL.Hash({ [A] = 3 }, {}) == Crypto.ToHex(Crypto.SHA512(A .. ":3|")):sub(1, 8),
        "the | is there without guild records too")
end

-- A shared person without a main in its record, its guild main leaving the guild ---------------------------------

fresh()
do
    local P, CLUB, A = ns.People, 1001, string.rep("a", 64)
    -- The record a player sends the guild's members with the Guild scope off, opted in to the rule, the main elsewhere.
    local record = { v = ns.Record.VERSION, id = A, rev = 1, chars = {
        [G1] = { name = "Ana First", ruleset = NORMAL, classID = WARRIOR },
        [G2] = { name = "Ana Second", ruleset = NORMAL, classID = WARRIOR },
    }, guild = { consent = false, id = CLUB, main = G1, forced = { [G1] = true, [G2] = true } } }
    P.Accept(record, false, { [G1] = true, [G2] = true })
    P.UpdateGuildMembers(CLUB, { [G1] = true, [G2] = true })
    check(P.Get(A).main == G1 and P.Nickname(A) == "Ana First", "a person is shown under its guild main")
    P.UpdateGuildMembers(CLUB, { [G2] = true })
    check(P.Get(A).main == G2 and P.Nickname(A) == "Ana Second",
        "its guild main gone and its record naming no main, under its other character")
end

-- A character linked by one guild's records, then in another guild's roster -------------------------------------

for _, loginOrder in ipairs({ { 1, 2 }, { 2, 1 } }) do
    fresh()
    local P, GR = ns.People, ns.GuildRecord
    local ALPHA, BETA = 1001, 2002
    local O, GO = string.rep("1", 64), "Player-70-000000F0"
    local ALPHA_IDENTITY, BETA_IDENTITY = "G00000000000000a1", "G00000000000000b1"
    local revision = 1792000000
    local function guildRecord(clubId, id, guid)
        revision = revision + 1
        return { v = GR.VERSION, guild = clubId, id = id, main = guid,
            chars = { [guid] = { name = "Bob Stone", ruleset = NORMAL, classID = WARRIOR } },
            signer = O, signerGuid = GO, rev = revision, sig = ("cd"):rep(64) }
    end
    P.Accept(makeRecord(O, 1, { GO }))
    P.Confirm(O, GO, 60)

    GR.Accept(guildRecord(ALPHA, ALPHA_IDENTITY, G1), 1)
    P.UpdateGuildMembers(BETA, { [G1] = true })
    check(not P.Exists(G1) and P.Get(ALPHA_IDENTITY) == nil,
        "a character another guild's roster lists left the guild whose record linked it: the link goes")
    check(pcall(GR.Accept, guildRecord(BETA, BETA_IDENTITY, G1), 1) and holderId(G1) == BETA_IDENTITY
        and select(2, P.Find(G1)).guild == BETA, "and the guild it joined links it")

    P.Reset()
    local clubs = { ALPHA, BETA }
    for _, i in ipairs(loginOrder) do P.ApplyGuild(clubs[i]) end
    P.UpdateGuildMembers(BETA, { [G1] = true })
    check(holderId(G1) == BETA_IDENTITY and select(2, P.Find(G1)).guild == BETA,
        "at login, the former guild's record doesn't take it back, in either order")
end

-- Leaving the beta --------------------------------------------------------------------------------------------

do
    local M = ns.Migrations
    local function betaData()
        local data = ns.Store.NewData()
        data.identity = { id = string.rep("a", 64), seed = string.rep("b", 64), rev = 12, nickname = "Annie", main = G1,
            chars = { [G1] = { name = "Ann Main", linked = true } }, guilds = { [7] = { nickname = "Ann" } } }
        data.people = { [string.rep("c", 64)] = { chars = {} } }
        data.guildSettings = { [7] = {} }
        data.whispers = { [G2] = { name = "Bob Main" } }
        data.nextManual, data.migrationVersion = 4, 7
        return data
    end

    local data, settings = betaData(), { migrationVersion = 2, chat = { nickname = { enable = false } } }
    M.LeaveBeta(data, settings)
    local identity = data.identity
    check(identity.id == nil and identity.seed == nil and identity.rev == 1 and identity.nickname == nil
        and next(identity.chars) == nil and identity.main == nil and identity.guilds == nil,
        "data no live client loaded yet is the beta's: it starts over as on a first install, my identity included")
    check(next(data.people) == nil and next(data.guildSettings) == nil and next(data.whispers) == nil
        and data.nextManual == 1 and data.migrationVersion == nil, "and so does everything else in it")
    check(settings.migrationVersion == nil and settings.chat.nickname.enable == false,
        "the settings keep everything; their migration count starts again with the live game's steps")

    data = betaData()
    data.addonVersion = "1.0.0"
    M.LeaveBeta(data, {})
    check(data.identity.chars[G1] ~= nil and next(data.people) ~= nil and data.migrationVersion == 7,
        "data a live client loaded keeps everything")
end

-- Guild requests --------------------------------------------------------------------------------------------

fresh()
do
    local GR, I = ns.GuildRecord, ns.Identity
    local CLUB = 22835221
    local A, O = string.rep("a", 64), string.rep("1", 64)
    I.EnsureKeys()
    I.Refresh(G1, "Ann Main", NORMAL, MAGE, nil, 10)
    I.Link(G1)
    local function base()
        return { v = GR.VERSION, guild = CLUB, id = A, chars = {}, signer = O, signerGuid = G1, rev = 1792000000,
            sig = ("cd"):rep(64) }
    end
    local r = base()
    r.requests = { nickname = { value = "Oswin", at = 1792000000, by = O }, main = { value = G2, at = 1792000000, by = O } }
    check(GR.Validate(r), "the guild's record about a player holds its requests: a nickname, a main")
    r.requests.role = { value = "healer", at = 1792000000, by = O }
    check(GR.Validate(r), "a kind a later version adds is kept")
    r = base(); r.requests = {}
    check(select(2, GR.Validate(r)) == "requests", "an empty set of requests refused")
    r = base(); r.requests = { nickname = { value = "", at = 1792000000, by = O } }
    check(select(2, GR.Validate(r)) == "requests", "a nickname asked that isn't a name refused")
    r = base(); r.requests = { main = { value = "Healz", at = 1792000000, by = O } }
    check(select(2, GR.Validate(r)) == "requests", "a main asked that isn't a GUID refused")
    r = base(); r.requests = { nickname = { value = "Oswin", at = 1792000000 } }
    check(select(2, GR.Validate(r)) == "requests", "a request without who asked refused")
    r = base(); r.id = "G3f9a1c207b4e5d61"; r.requests = { nickname = { value = "Oswin", at = 1792000000, by = O } }
    check(select(2, GR.Validate(r)) == "requests", "a guild identity is asked nothing")

    local asked = GR.Ask(CLUB, A, "nickname", "Oswin")
    check(GR.Validate(asked) and asked.requests.nickname.value == "Oswin" and asked.requests.nickname.by == I.Id(),
        "an officer's request is signed in the guild's record about the player")
    local again = GR.Ask(CLUB, A, "nickname", "Oz")
    check(again.requests.nickname.value == "Oz" and again.rev > asked.rev, "a new request of the same kind replaces it")
    local both = GR.Ask(CLUB, A, "main", G2)
    check(both.requests.nickname.value == "Oz" and both.requests.main.value == G2, "and keeps the other kind")
    local dismissed = GR.Dismiss(CLUB, A, "nickname")
    check(GR.Validate(dismissed) and dismissed.requests.nickname == nil and dismissed.requests.main.value == G2,
        "dismissing a request removes it, and only it")
    check(GR.Dismiss(CLUB, A, "main").requests == nil, "the last one dismissed leaves no requests")

    check(I.AnsweredRequestAt(CLUB, "nickname") == nil, "no request answered yet")
    local revision = I.Revision()
    I.AnswerRequest(CLUB, "nickname", 1792000005)
    check(I.AnsweredRequestAt(CLUB, "nickname") == 1792000005 and I.Revision() == revision
        and not I.HasGuildContent(CLUB) and I.UnsignedRecord(true, CLUB, NORMAL).guild.id == nil,
        "an answer is kept on my side only: no revision, nothing sent")
end

-- Guild roster export ------------------------------------------------------------------------------------------

fresh()
do
    local GR, I, P = ns.GuildRecord, ns.Identity, ns.People
    -- The roster's module, without the UI modules it reads only to build rows.
    ns.L, ns.Lists, ns.PersonBrowser = {}, {}, {}
    assert(loadfile(root .. "/UI/Main/GuildRoster.lua"))("WhosWho", ns)
    IsInGuild = function() return true end
    GetClassInfo = function(classID) return ({ [WARRIOR] = "Warrior", [MAGE] = "Mage" })[classID] end
    date = os.date

    local CLUB = 22835221
    local ME, A, BOB = UnitGUID("player"), string.rep("a", 64), "G3f9a1c207b4e5d61"
    clock = 1800000000
    I.EnsureKeys()
    I.Refresh(ME, "Zed Self", NORMAL, MAGE, nil, 60)
    I.Link(ME)
    I.SetGuild(ME, CLUB)
    I.ReachedMaxLevel(ME)

    -- A player whose record lists G1 (main, at the highest level since some time) and G2; the guild links G3 to them.
    local record = makeRecord(A, 1, { G1, G2 }, 'Ann, "the Bold"')
    record.chars[G1].maxLevelAt = clock - 86400
    P.Accept(record)
    local function guildRecord(id, chars, main, nickname)
        return { v = GR.VERSION, guild = CLUB, id = id, nickname = nickname, main = main, chars = chars,
            signer = string.rep("1", 64), signerGuid = G5, rev = 1792000000, sig = ("cd"):rep(64) }
    end
    GR.Accept(guildRecord(A, { [G3] = { name = "Ann Third", ruleset = NORMAL, classID = MAGE } }), 1, true)
    -- A guild identity holding G4; G5 no identity holds.
    GR.Accept(guildRecord(BOB, { [G4] = { name = "Bob Stone", ruleset = NORMAL, classID = WARRIOR } }, G4, "Bob"), 1, true)

    local function member(guid, name, classID, online, lastOnline)
        return { guid = guid, name = name, classID = classID, level = 60, online = online, rank = "Member", rankIndex = 3,
            lastOnline = lastOnline }
    end
    local csv = ns.GuildRoster.Csv({
        member(G5, "Una Known", nil, false, nil), member(G4, "Bob Stone", WARRIOR, false, 7200),
        member(G2, "N2", MAGE, false, 3600), member(ME, "Zed Self", MAGE, true), member(G3, "Ann Third", MAGE, false, nil),
        member(G1, "N1", MAGE, true),
    })
    local lines = {}
    for line in csv:gmatch("[^\n]+") do lines[#lines + 1] = line end
    local at = function(seconds) return os.date("%Y-%m-%d %H:%M", seconds) end
    local expected = {
        "Identity ID,Nickname,Character,GUID,Class,Level,Rank,Last seen,Reached max level,State,Main,Added by officer",
        ('%s,"Ann, ""the Bold""",N1,%s,Mage,60,Member,%s,%s,listed,true,false'):format(A, G1, at(clock), at(clock - 86400)),
        ('%s,"Ann, ""the Bold""",Ann Third,%s,Mage,60,Member,,,guild,false,true'):format(A, G3),
        ('%s,"Ann, ""the Bold""",N2,%s,Mage,60,Member,%s,,listed,false,false'):format(A, G2, at(clock - 3600)),
        ("%s,Bob,Bob Stone,%s,Warrior,60,Member,%s,,guild,true,true"):format(BOB, G4, at(clock - 7200)),
        ("%s,Zed Self,Zed Self,%s,Mage,60,Member,%s,%s,confirmed,true,false"):format(I.Id(), ME, at(clock), at(clock)),
        (",,Una Known,%s,,60,Member,,,,false,false"):format(G5),
    }
    check(#lines == #expected, "the export holds the header and a line per member")
    for i, line in ipairs(expected) do
        check(lines[i] == line, "export line " .. i .. ": " .. tostring(lines[i]))
    end
end

if failures > 0 then
    print(("%d of %d checks FAILED"):format(failures, checks))
    os.exit(1)
end
print(("ALL %d MODEL CHECKS PASSED"):format(checks))
