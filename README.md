# Who's Who

Link all your characters into one identity, choose who can see it, and recognise people across their alts.

For **World of Warcraft: Forever**. Source code, issues and releases: [github.com/yannlugrin/WhosWho](https://github.com/yannlugrin/WhosWho).

> What is marked *coming* isn't built yet. Please report what goes wrong or any suggestion (see [Reporting a problem](#reporting-a-problem)).

## Features

- **One identity for all your characters.** Link the characters you play and pick your main: you're shown under its name, or under a nickname if you set one. The first time you log in on a character, Who's Who asks whether to link it. Manage it all in the **My identity** tab, or with `/ww link`, `/ww main` and `/ww nick`.
- **A different nickname or main in each guild.** In My identity, **In my guilds** sets the nickname and the main a guild's members see; everyone else sees your usual ones.
- **Several game accounts, one person.** If you play on more than one game account, link them in **Settings › Who's Who › Other accounts**: paste each account's link code on the other, and choose which one is your main identity. Players who know both accounts see one person, with your main identity's nickname and all your characters; My identity lists your other accounts' characters too. Players on an older Who's Who keep seeing two people.
- **One account, several computers.** Playing the same account on another computer, import this computer's code there, from **Settings › Who's Who › Other computers** or from the dialog at your first login: it takes your identity and your settings, so players keep seeing one person. The people you know, with your nicknames and notes, stay on each computer.
- **You decide who sees it.** Share with your guild, your friends (WoW friends, and Battle.net friends playing WoW: Forever, whatever character or server they play), your party or raid, or the people you whisper. Guild and friends are on by default, and nothing is shared until you link a character or accept a guild's rule.
- **Recognise people across their alts.** When someone shares their identity with you, the **People** tab lists them with their characters, who is online and when you last saw them. Their nickname shows next to their name in chat and in their tooltip, on every character they linked, and the tooltip lists their other characters.
- **Your own nickname and notes.** In the People tab, give anyone your own nickname for them and write notes about them, seen only by you, or forget them. The start of the note shows in their tooltip.
- **Always up to date.** Your identity reaches the people you share with when you log in, level up, log out, join a group or a guild, add a friend, turn a sharing option on or whisper someone, and people who come online or join your group later get it too. The people you whisper keep getting it for a time you choose in the settings (3 hours by default).
- **Link players who don't use the add-on.** Start a person from one of their characters and link their other characters to them, or add an alt you know to someone's shared identity. A small mark shows what the player didn't share themselves.
- **Right-click any player**, from their unit frame, the guild roster, your friends, recent contacts or their name in chat, to link their character to a person, show that person, make it their main or unlink it. In gamepad mode, these entries are only in the People and Guild tabs' menus.
- **Your whole guild, known to everyone.** Once the guild master or an officer enables Who's Who for the guild, in a new tab of the guild panel, guild members pass on to each other the identities guildmates shared, so you recognise every guildmate who uses Who's Who, even one you've never been online with. The window's **Guild** tab then lists your guildmates by identity, and the members not known yet.
- **Guilds that link alts to mains.** The guild master or an officer can require it. Each member is asked first: link their characters in the guild, share them with the guild only without linking them, or refuse, and Who's Who then shares nothing with that guild. Only the guild sees the characters they didn't link.
- **Guild links.** The guild master and officers can link members' characters for the whole guild, from the Guild tab's right-click menu: to a member's identity, or to a new person for someone who doesn't use Who's Who. Every member sees them; what a player shares about themselves always comes first.
- **Guild requests.** The guild master and officers can suggest a nickname or a main to a member, from the Guild tab's right-click menu. The member accepts, edits or refuses it, and the officers see which requests are done.
- **Guild export.** The guild master and officers can export the guild from the guild window's Who's Who tab: one line per member with its identity, nickname, main and the characters officers linked, ready to paste into a spreadsheet.
- **Guild invites for your alts.** Playing an alt outside a guild where another of your characters is, click **Invitation…** on that guild's line in My identity and pick an officer: Who's Who sends them the request, and their Who's Who shows a dialog to invite your alt with one click. No whisper to type, no invite to wait for by hand. The guild master or an officer turns it on in the guild's Who's Who settings.
- **Officers, by guild permission.** Who's Who follows the permissions of each rank in the game's guild settings, not the rank's name or place: **Modify Guild Info** to change the guild's Who's Who settings (enable it, require linking, allow invite requests); **Edit Officer Note** to link characters for the guild, send guild requests, and pass on to guildmates the identities they don't hold yet. The guild master can do all of it.
- **Nicknames on nameplates.** Optionally, the nickname above or below friendly players' names on their nameplates, outside dungeons and raids.
- **Told when a newer version is out.** Once a session, when another player's Who's Who is a newer release than yours, a line in chat says so. You can turn it off in the settings.
- *Coming:* **Review** what Who's Who changed on its own, for example when a player you linked yourself starts sharing their own identity.

Open the window with the minimap button or `/ww open`; Who's Who's entry in the add-on compartment next to the minimap opens its settings. Right-click either for a menu. In the game's Key Bindings, under Who's Who, you can set a key to show or hide the window, and one to show or hide the guild window on its Who's Who tab; none is set by default.

## Privacy

- Nothing about you leaves your client until you link a character to your identity or accept a guild's rule. A character that shares nothing still lets its guild know it uses Who's Who, without any identity, to learn the guild's rules.
- A character you unlink tells the players who knew it, each time you log in on it, that it belongs to no identity, so they drop it, even if they were offline when you unlinked it. That message doesn't carry your identity: nobody can trace the character back to you from it.
- Who's Who never sends BattleTags or Battle.net account information. It keeps your Battle.net friends' BattleTags on your computer only, to show them in the People tab.
- In a guild that requires linking, nothing is shared with it until you accept. The characters you share there without linking them are seen by its members only, never outside it. Once you accepted, only leaving the guild stops sharing with it.
- Your identity is signed with a key that stays on your computer, and on your other computers if you copy it there with the Other computers code, so nobody else can change it, even when it is passed along by other players.
- What a player shares about themselves can't be changed by others. You can still give anyone your own nickname for them; only you see it.
- **Forget me** in the settings unlinks all your characters and removes your nickname; players who know you forget you too, once Who's Who reaches them.

## Commands

| Command | What it does |
|---|---|
| `/ww open` | Show or hide the Who's Who window |
| `/ww guild` | Show or hide the guild window on its Who's Who tab |
| `/ww status` | The version, the newest one another player's Who's Who announced this session, your nickname, this character's link and how many characters are linked, and whether Who's Who is on for your guild |
| `/ww main` | Make the character you are playing your main |
| `/ww link` / `/ww unlink` | Link or unlink the character you are playing |
| `/ww nick <name>` | Set your nickname (`/ww nick` alone goes back to your main character's name) |
| `/ww scope` | Who you share your identity with: guild, friends, whispers, group, each on or off |
| `/ww scope <scope> <on\|off>` | Turn one of them on or off, for example `/ww scope group on` |
| `/ww people` | The 10 people you saw most recently, with their characters |
| `/ww people <character name>` | The people with a character of that name |
| `/ww settings` | Open the Who's Who settings |
| `/ww debug <on\|off>` | Turn the diagnostic mode on or off, to report a problem: Who's Who keeps the messages it sends and receives (Settings → Who's Who → Diagnostic) and prints them in chat |

## Looks

The windows use the default game look. With EllesmereUI installed, they take your EllesmereUI theme.

## Reporting a problem

Open an issue on [GitHub](https://github.com/yannlugrin/WhosWho/issues) with what you did, what you expected and what happened. For a problem between two players, turn on `/ww debug on` on both sides, reproduce it, and add the lines Who's Who printed.

## Contributing

Contributions are welcome. [CONTRIBUTING.md](https://github.com/yannlugrin/WhosWho/blob/main/CONTRIBUTING.md) explains how to set up the add-on from the repository, run the checks, and which documents to update.

## License

MIT. See [LICENSE](https://github.com/yannlugrin/WhosWho/blob/main/LICENSE).
