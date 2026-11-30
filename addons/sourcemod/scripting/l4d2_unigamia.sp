/**
 * l4d2_unigamia -- server info for the |UGA| L4D2 server.
 *
 * When a human player becomes a special infected (ghost spawn) or a Tank, they get a private
 * chat message describing that class's bonuses on this server. Each player sees each class's
 * message only "max_shows" times; the count is saved per SteamID with clientprefs, so it carries
 * over between maps and reconnects.
 *
 * Messages and settings are read from addons/sourcemod/configs/l4d2_unigamia.cfg (KeyValues).
 * Reload with sm_unigamia_reload. Keep this file ASCII-only.
 */
#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <clientprefs>
#include <left4dhooks>

#define PLUGIN_VERSION "1.1.0"
#define CONFIG_PATH    "configs/l4d2_unigamia.cfg"
#define LINE_LEN       256
#define TEAM_INFECTED  3

// Indexed by L4D2 m_zombieClass. 7 is the Witch, which is never a player.
#define CLASS_COUNT 9
static const char g_sClassKey[CLASS_COUNT][] =
{
	"", "smoker", "boomer", "hunter", "spitter", "jockey", "charger", "", "tank"
};

// Seconds during which a second trigger for the same class is ignored (tank_spawn and
// L4D_OnReplaceTank can both fire for one Tank).
#define DEDUPE_TIME 10.0

int      g_iMaxShows = 3;
float    g_fDelay = 1.0;
char     g_sTag[64];
ArrayList g_aLines[CLASS_COUNT];
Cookie   g_hCookie[CLASS_COUNT];

int   g_iSeen[MAXPLAYERS + 1][CLASS_COUNT];
bool  g_bLoaded[MAXPLAYERS + 1];
float g_fLastShown[MAXPLAYERS + 1][CLASS_COUNT];

public Plugin myinfo =
{
	name        = "L4D2 Unigamia",
	author      = "UGA",
	description = "Tells players the server's special infected bonuses when they spawn as one",
	version     = PLUGIN_VERSION,
	url         = ""
};

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	if (GetEngineVersion() != Engine_Left4Dead2)
	{
		strcopy(error, err_max, "l4d2_unigamia supports Left 4 Dead 2 only.");
		return APLRes_SilentFailure;
	}
	return APLRes_Success;
}

public void OnPluginStart()
{
	CreateConVar("l4d2_unigamia_version", PLUGIN_VERSION, "L4D2 Unigamia version",
		FCVAR_NOTIFY | FCVAR_DONTRECORD);

	char name[64], desc[96];
	for (int c = 0; c < CLASS_COUNT; c++)
	{
		g_aLines[c] = new ArrayList(ByteCountToCells(LINE_LEN));
		if (g_sClassKey[c][0] == '\0')
			continue;
		FormatEx(name, sizeof(name), "l4d2_unigamia_seen_%s", g_sClassKey[c]);
		FormatEx(desc, sizeof(desc), "Times the %s info message was shown", g_sClassKey[c]);
		g_hCookie[c] = new Cookie(name, desc, CookieAccess_Private);
	}

	HookEvent("tank_spawn", Event_TankSpawn);

	RegAdminCmd("sm_unigamia_reload", Cmd_Reload, ADMFLAG_CONFIG,
		"Reload l4d2_unigamia.cfg");
	RegAdminCmd("sm_unigamia_reset", Cmd_Reset, ADMFLAG_CONFIG,
		"sm_unigamia_reset [target] -- reset info-message counts (default: yourself)");

	LoadConfig();

	// Late load: pick up players who are already connected.
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && !IsFakeClient(i) && AreClientCookiesCached(i))
			OnClientCookiesCached(i);
	}
}

// ---------------------------------------------------------------------------
// Config
// ---------------------------------------------------------------------------

bool LoadConfig()
{
	for (int c = 0; c < CLASS_COUNT; c++)
		g_aLines[c].Clear();

	char path[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, path, sizeof(path), CONFIG_PATH);

	KeyValues kv = new KeyValues("Unigamia");
	if (!kv.ImportFromFile(path))
	{
		LogError("Could not read %s -- no messages will be shown.", path);
		delete kv;
		return false;
	}

	if (kv.JumpToKey("settings"))
	{
		g_iMaxShows = kv.GetNum("max_shows", 3);
		g_fDelay = kv.GetFloat("delay", 1.0);
		kv.GetString("tag", g_sTag, sizeof(g_sTag), "");
		kv.GoBack();
	}

	if (kv.JumpToKey("messages"))
	{
		char line[LINE_LEN];
		for (int c = 0; c < CLASS_COUNT; c++)
		{
			if (g_sClassKey[c][0] == '\0' || !kv.JumpToKey(g_sClassKey[c]))
				continue;
			// Every key in the class section is one chat line, in file order.
			if (kv.GotoFirstSubKey(false))
			{
				do
				{
					kv.GetString(NULL_STRING, line, sizeof(line));
					if (line[0] != '\0')
						g_aLines[c].PushString(line);
				}
				while (kv.GotoNextKey(false));
				kv.GoBack();
			}
			kv.GoBack();
		}
	}

	delete kv;
	return true;
}

public Action Cmd_Reload(int client, int args)
{
	if (LoadConfig())
		ReplyToCommand(client, "[Unigamia] Reloaded %s (max_shows %d).", CONFIG_PATH, g_iMaxShows);
	else
		ReplyToCommand(client, "[Unigamia] Failed to read %s -- see the error log.", CONFIG_PATH);
	return Plugin_Handled;
}

public Action Cmd_Reset(int client, int args)
{
	int targets[MAXPLAYERS];
	int count;
	char targetName[MAX_TARGET_LENGTH];

	if (args < 1)
	{
		if (client == 0)
		{
			ReplyToCommand(client, "Usage: sm_unigamia_reset <target>");
			return Plugin_Handled;
		}
		targets[0] = client;
		count = 1;
		GetClientName(client, targetName, sizeof(targetName));
	}
	else
	{
		char pattern[64];
		bool tnIsMl;
		GetCmdArg(1, pattern, sizeof(pattern));
		count = ProcessTargetString(pattern, client, targets, sizeof(targets),
			COMMAND_FILTER_NO_BOTS, targetName, sizeof(targetName), tnIsMl);
		if (count <= 0)
		{
			ReplyToTargetError(client, count);
			return Plugin_Handled;
		}
	}

	for (int t = 0; t < count; t++)
	{
		int target = targets[t];
		for (int c = 0; c < CLASS_COUNT; c++)
		{
			g_iSeen[target][c] = 0;
			if (g_hCookie[c] != null && AreClientCookiesCached(target))
				g_hCookie[c].Set(target, "0");
		}
	}
	ReplyToCommand(client, "[Unigamia] Reset info-message counts for %s.", targetName);
	return Plugin_Handled;
}

// ---------------------------------------------------------------------------
// Per-player counts
// ---------------------------------------------------------------------------

public void OnClientConnected(int client)
{
	g_bLoaded[client] = false;
	for (int c = 0; c < CLASS_COUNT; c++)
	{
		g_iSeen[client][c] = 0;
		g_fLastShown[client][c] = 0.0;
	}
}

public void OnClientCookiesCached(int client)
{
	if (IsFakeClient(client))
		return;

	char value[12];
	for (int c = 0; c < CLASS_COUNT; c++)
	{
		if (g_hCookie[c] == null)
			continue;
		g_hCookie[c].Get(client, value, sizeof(value));
		g_iSeen[client][c] = StringToInt(value);
	}
	g_bLoaded[client] = true;
}

// ---------------------------------------------------------------------------
// Triggers
// ---------------------------------------------------------------------------

// Fires when a special infected player starts a life as a ghost (class already chosen).
public void L4D_OnEnterGhostState(int client)
{
	QueueMessage(client);
}

public void Event_TankSpawn(Event event, const char[] name, bool dontBroadcast)
{
	QueueMessage(GetClientOfUserId(event.GetInt("userid")));
}

// Tank control passing to another player (frustration or AI -> player).
public void L4D_OnReplaceTank(int tank, int newtank)
{
	QueueMessage(newtank);
}

void QueueMessage(int client)
{
	if (client < 1 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
		return;
	// Short delay so the class is set and the line isn't buried in spawn chat.
	CreateTimer(g_fDelay, Timer_Show, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_Show(Handle timer, int userid)
{
	int client = GetClientOfUserId(userid);
	if (client == 0 || !IsClientInGame(client) || GetClientTeam(client) != TEAM_INFECTED)
		return Plugin_Stop;

	int zclass = GetEntProp(client, Prop_Send, "m_zombieClass");
	if (zclass < 1 || zclass >= CLASS_COUNT || g_aLines[zclass].Length == 0)
		return Plugin_Stop;

	float now = GetGameTime();
	if (g_fLastShown[client][zclass] > 0.0 && now - g_fLastShown[client][zclass] < DEDUPE_TIME)
		return Plugin_Stop;

	// max_shows 0 = always show. Until the saved count has loaded, show without counting.
	if (g_iMaxShows > 0 && g_bLoaded[client] && g_iSeen[client][zclass] >= g_iMaxShows)
		return Plugin_Stop;

	g_fLastShown[client][zclass] = now;
	ShowLines(client, zclass);

	if (g_bLoaded[client])
	{
		g_iSeen[client][zclass]++;
		char value[12];
		IntToString(g_iSeen[client][zclass], value, sizeof(value));
		g_hCookie[zclass].Set(client, value);
	}
	return Plugin_Stop;
}

// ---------------------------------------------------------------------------
// Output
// ---------------------------------------------------------------------------

void ShowLines(int client, int zclass)
{
	char line[LINE_LEN], out[LINE_LEN + 64];
	char countStr[16];
	if (g_iMaxShows > 0)
		FormatEx(countStr, sizeof(countStr), "%d/%d", g_iSeen[client][zclass] + 1, g_iMaxShows);

	for (int i = 0; i < g_aLines[zclass].Length; i++)
	{
		g_aLines[zclass].GetString(i, line, sizeof(line));
		if (g_sTag[0] != '\0')
			FormatEx(out, sizeof(out), "%s %s", g_sTag, line);
		else
			strcopy(out, sizeof(out), line);

		ReplaceString(out, sizeof(out), "{count}", countStr);
		ReplaceCvarTags(out, sizeof(out));
		ReplaceColorTags(out, sizeof(out));
		// Leading \x01 so the first color code is honored.
		PrintToChat(client, "\x01%s", out);
	}
}

// {cvar:name} -> the cvar's current value, so messages stay in sync with server.cfg.
// {pct:name}  -> the change from the game's default value, e.g. "+150%" or "-25%".
void ReplaceCvarTags(char[] buffer, int maxlen)
{
	ReplaceCvarTagsOf(buffer, maxlen, "cvar", false);
	ReplaceCvarTagsOf(buffer, maxlen, "pct", true);
}

void ReplaceCvarTagsOf(char[] buffer, int maxlen, const char[] prefix, bool percent)
{
	char open[16], name[64], tag[80], value[64];
	FormatEx(open, sizeof(open), "{%s:", prefix);
	int openLen = strlen(open);
	int start;
	while ((start = StrContains(buffer, open)) != -1)
	{
		int nameStart = start + openLen;
		int end = FindCharInString(buffer[nameStart], '}');
		if (end == -1)
			break;

		int nameLen = end + 1;   // strcopy size includes the terminator
		if (nameLen > sizeof(name))
			nameLen = sizeof(name);
		strcopy(name, nameLen, buffer[nameStart]);
		FormatEx(tag, sizeof(tag), "%s%s}", open, name);

		ConVar cv = FindConVar(name);
		if (cv == null)
			strcopy(value, sizeof(value), "?");
		else if (percent)
			FormatPercentChange(cv, value, sizeof(value));
		else
			cv.GetString(value, sizeof(value));

		// A name too long for the buffer won't match; stop instead of looping forever.
		if (ReplaceString(buffer, maxlen, tag, value) == 0)
			break;
	}
}

// Percent change of a cvar from its default, rounded, always signed. Falls back to the raw
// value when the default is 0 (no meaningful percentage).
void FormatPercentChange(ConVar cv, char[] out, int maxlen)
{
	char def[64];
	cv.GetDefault(def, sizeof(def));
	float defValue = StringToFloat(def);
	if (defValue == 0.0)
	{
		cv.GetString(out, maxlen);
		return;
	}

	int pct = RoundToNearest((cv.FloatValue - defValue) / FloatAbs(defValue) * 100.0);
	FormatEx(out, maxlen, "%s%d%%", pct >= 0 ? "+" : "", pct);
}

void ReplaceColorTags(char[] buffer, int maxlen)
{
	ReplaceString(buffer, maxlen, "{default}", "\x01", false);
	ReplaceString(buffer, maxlen, "{lightgreen}", "\x03", false);
	ReplaceString(buffer, maxlen, "{orange}", "\x04", false);
	ReplaceString(buffer, maxlen, "{olive}", "\x05", false);
	ReplaceString(buffer, maxlen, "{green}", "\x05", false);
}
