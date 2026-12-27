-- Makes the interop accounts contacts of each other, since a call rings only between contacts. fixture-guest.sh runs it
-- inside Prosody through `prosodyctl shell` when it provisions. Leaves other contacts and names alone.
local rm = require "prosody.core.rostermanager";

local accounts = {};
for line in io.lines("/Users/lume/fixture/etc/interop-accounts") do
	local user, host = line:match("^([^#%s@]+)@(%S+)%s");
	if user then table.insert(accounts, { user = user, host = host }); end
end

for _, owner in ipairs(accounts) do
	local roster = assert(rm.load_roster(owner.user, owner.host), "loading the roster of " .. owner.user);
	for _, contact in ipairs(accounts) do
		if contact ~= owner then
			local jid = contact.user .. "@" .. contact.host;
			roster[jid] = roster[jid] or { groups = {} };
			roster[jid].subscription, roster[jid].ask = "both", nil;
		end
	end
	assert(rm.save_roster(owner.user, owner.host, roster), "saving the roster of " .. owner.user);
end
return "contacts";
