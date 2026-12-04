-- Confirms the baseline seed.lua writes, reading Prosody's storage. fixture-guest.sh runs it inside Prosody through
-- `prosodyctl shell` after every reset. It returns "baseline ok", or raises an error naming the first item that
-- does not hold.
local um = require "prosody.core.usermanager";
local sm = require "prosody.core.storagemanager";

local etc = "/Users/lume/fixture/etc";
local host = "ducko.test";

local env = dofile(etc .. "/env.lua");

local function check(condition, item)
	if not condition then error("baseline check failed: " .. item, 0); end
end

-- A store read returns nil and an error when the read itself failed, which must not pass as empty. A successful
-- archive query can return a second value too, its total.
local function read(store, owner, value, err)
	check(value ~= nil or err == nil, "reading " .. store .. " for " .. owner .. " (" .. tostring(err) .. ")");
	return value;
end

local users, all = {}, {};
for _, name in ipairs({ "ALICE", "BOB", "CAROL", "DAVE" }) do
	local user = env["DUCKO_TEST_" .. name .. "_JID"]:match("^([^@]+)@");
	check(um.user_exists(user, host), user .. " exists");
	check(um.test_password(user, host, env["DUCKO_TEST_" .. name .. "_PASSWORD"]), user .. " accepts its fixture password");
	users[name] = user;
	all[#all + 1] = user;
end

local rosters = sm.open(host, "roster");
local function contacts(user)
	local found = {};
	for contact, item in pairs(read("roster", user, rosters:get(user)) or {}) do
		if contact then found[contact] = item; end
	end
	return found;
end
local function count(t)
	local n = 0;
	for _ in pairs(t) do n = n + 1; end
	return n;
end

local alice = contacts(users.ALICE);
check(count(alice) == 2, users.ALICE .. "'s roster holds exactly " .. users.BOB .. " and " .. users.CAROL);
for _, peer in ipairs({ users.BOB, users.CAROL }) do
	local item = alice[peer .. "@" .. host];
	check(item and item.subscription == "both" and (item.name or ""):find(peer, 1, true),
		peer .. " is on " .. users.ALICE .. "'s roster at subscription=both, named after its localpart");
	local back = contacts(peer);
	check(count(back) == 1, peer .. "'s roster holds exactly " .. users.ALICE);
	local reverse = back[users.ALICE .. "@" .. host];
	check(reverse and reverse.subscription == "both" and (reverse.name or ""):find(users.ALICE, 1, true),
		users.ALICE .. " is on " .. peer .. "'s roster at subscription=both, named after its localpart");
end
check(count(contacts(users.DAVE)) == 0, users.DAVE .. " has an empty roster");
for _, user in ipairs(all) do
	check(not contacts(user)[users.DAVE .. "@" .. host], users.DAVE .. " is on no roster (" .. user .. ")");
end

local pep_nodes = sm.open(host, "pep");
for _, user in ipairs(all) do
	local nodes = read("pep", user, pep_nodes:get(user)) or {};
	for node in pairs(nodes) do
		check(user == users.ALICE and node == "urn:xmpp:vcard4", "no PEP node " .. node .. " for " .. user);
	end
end
local pep = prosody.hosts[host].modules.pep.get_pep_service(users.ALICE);
local ok, _, vcard = pep:get_last_item("urn:xmpp:vcard4", true);
local fn = ok and vcard and vcard.tags[1] and vcard.tags[1]:get_child("fn");
check(fn and fn:get_child_text("text") == "Alice Fixture", users.ALICE .. "'s vCard holds the seeded full name");

for _, store in ipairs({ "blocklist", "private", "vcard" }) do
	local data = sm.open(host, store);
	for _, user in ipairs(all) do
		check(not read(store, user, data:get(user)), "no " .. store .. " data for " .. user);
	end
end
for _, store in ipairs({ "archive", "offline" }) do
	local messages = sm.open(host, store, "archive");
	for _, user in ipairs(all) do
		local items = read(store, user, messages:find(user, { limit = 1 }));
		check(items and not items(), "no " .. store .. " messages for " .. user);
	end
end

local room_jid, room_name = env.DUCKO_TEST_PUBLIC_ROOM, env.DUCKO_TEST_PUBLIC_ROOM_NAME;
local muc_host = room_jid:match("@(.+)$");
local muc = prosody.hosts[muc_host].modules.muc;
local room = muc.get_room_from_jid(room_jid);
check(room and room:get_persistent() and room:get_public() and room:get_name() == room_name,
	room_jid .. " exists as a named, public, persistent room");
local persistent = read("persistent", muc_host, sm.open(muc_host, "persistent"):get(nil)) or {};
for jid in pairs(persistent) do
	check(jid == room_jid, "no other persistent room (" .. jid .. ")");
end
for other in muc.each_room() do
	check(other.jid == room_jid, "no other room (" .. other.jid .. ")");
end

return "baseline ok";
