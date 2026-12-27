-- Writes what every client sends and receives to logs/stanzas.log, until Prosody restarts. fixture-guest.sh runs it inside
-- Prosody through `prosodyctl shell`. Another run starts the log anew.
local filters = require "prosody.util.filters";
local time = require "prosody.util.time";

local path = "/Users/lume/fixture/logs/stanzas.log";
assert(io.open(path, "w")):close();
if prosody.ducko_stanza_log then return "stanza log emptied"; end
prosody.ducko_stanza_log = true;

local log = assert(io.open(path, "a"));
log:setvbuf("line");
local logged = { message = true, iq = true, presence = true };

local function attach(session)
	if not (session.type or ""):match("^c2s") then return; end
	local function write(direction)
		return function (stanza)
			if logged[stanza.name] then
				local now = time.now();
				log:write(os.date("%H:%M:%S", math.floor(now)), (".%03d "):format(math.floor(now % 1 * 1000)),
					session.full_jid or session.username or "?", direction, tostring(stanza), "\n");
			end
			return stanza;
		end
	end
	-- First to see what arrives, and last to see what leaves.
	filters.add_filter(session, "stanzas/in", write(" > "), 1000);
	filters.add_filter(session, "stanzas/out", write(" < "), -1000);
end
filters.add_filter_hook(attach);
for _, session in pairs(prosody.full_sessions) do attach(session); end

return "stanza log started";
