-- Reads fixture.env's `export KEY=value` lines into a table for seed.lua and check.lua, dropping one pair of matching
-- double or single quotes around a value, as zsh does when it sources the file.
local env = {};
for line in io.lines("/Users/lume/fixture/etc/fixture.env") do
	local key, value = line:match("^export ([%w_]+)=(.*)$");
	if key then env[key] = value:match('^"(.*)"$') or value:match("^'(.*)'$") or value; end
end
return env;
