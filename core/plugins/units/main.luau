-- Type an amount, a unit, "to" (or "in") and another unit: 5 km to mi, 70 kg in lb, 98.6 f to c.
-- Enter copies the converted number. Units of different kinds (km to kg) give no answer.

-- Each unit is a kind and its size in that kind's base unit (metre, gram, litre, byte, second).
local units = {
	mm = { "length", 0.001 }, cm = { "length", 0.01 }, m = { "length", 1 }, km = { "length", 1000 },
	["in"] = { "length", 0.0254 }, ft = { "length", 0.3048 }, yd = { "length", 0.9144 }, mi = { "length", 1609.344 },
	mg = { "mass", 0.001 }, g = { "mass", 1 }, kg = { "mass", 1000 }, oz = { "mass", 28.349523125 }, lb = { "mass", 453.59237 },
	ml = { "volume", 0.001 }, l = { "volume", 1 }, gal = { "volume", 3.785411784 }, cup = { "volume", 0.2365882365 },
	b = { "data", 1 }, kb = { "data", 1000 }, mb = { "data", 1e6 }, gb = { "data", 1e9 }, tb = { "data", 1e12 },
	s = { "time", 1 }, min = { "time", 60 }, h = { "time", 3600 }, d = { "time", 86400 },
}

local function temperature(v, from, to)
	local c
	if from == "c" then c = v elseif from == "f" then c = (v - 32) * 5 / 9 elseif from == "k" then c = v - 273.15 else return nil end
	if to == "c" then return c elseif to == "f" then return c * 9 / 5 + 32 elseif to == "k" then return c + 273.15 end
	return nil
end

local function format(n)
	return string.format("%.6g", n)
end

local M = {}

function M.query(q)
	local lower = q:lower()
	local amount, from, to = lower:match("^%s*(%-?[%d%.]+)%s*(%a+)%s+to%s+(%a+)%s*$")
	if not amount then
		amount, from, to = lower:match("^%s*(%-?[%d%.]+)%s*(%a+)%s+in%s+(%a+)%s*$")
	end
	local v = tonumber(amount)
	if not v or not from or not to then return {} end
	local out = temperature(v, from, to)
	if not out then
		local a, b = units[from], units[to]
		if not a or not b or a[1] ~= b[1] then return {} end
		out = v * a[2] / b[2]
	end
	local text = format(out)
	return { { title = "= " .. text .. " " .. to, subtitle = amount .. " " .. from, action = { kind = "copy", text = text } } }
end

return M
