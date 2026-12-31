-- Auto-quest by walking, with a menu. Every switch is off until you turn it on in the Auto tab.
-- P = start/stop, RightShift = show/hide the menu (both can be changed in Settings). Re-run the file to reload it.
-- Load it with: loadstring(game:HttpGet("https://raw.githubusercontent.com/Annihilationdog/autoquest/main/autoquest.luau"))()
if not game:IsLoaded() then game.Loaded:Wait() end
if setthreadidentity then setthreadidentity(2) end -- the game's own modules only open at this level
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local PFS = game:GetService("PathfindingService")
local UIS = game:GetService("UserInputService")
local Http = game:GetService("HttpService")
local lp = Players.LocalPlayer

local env = getgenv()
if env.AutoQuest then
	env.AutoQuest.running, env.AutoQuest.alive = false, false
	if env.AutoQuest.gui then env.AutoQuest.gui:Destroy() end
	if env.AutoQuest.line then env.AutoQuest.line:Destroy() end
end
env.AutoQuestSkips = env.AutoQuestSkips or {}

local S = {
	alive = true, running = false, working = false, replan = false,
	status = "ready", plan = {}, quests = {}, log = {},
	trips = 0, turnedIn = {}, dispensed = {}, bought = {}, hatched = 0, kills = 0, used = 0, honey = 0, active = 0, skips = env.AutoQuestSkips,
}
env.AutoQuest = S

---------------------------------------------------------------- settings
local FILE = "autoquest_settings.json"
local BEHAVIOUR = { -- what the script does. Every switch starts off.
	farm = false, turnIn = false, acceptNew = false, dispensers = false, tokens = false,
	buyGear = false, buyEggs = false, hatch = false, hatchSpecial = false, feed = false, questItems = false,
	mobs = {}, items = {}, off = {},
	mode = "most", field = "", bag = 100, retreat = 40, itemEvery = 60, itemKeep = 0,
}
local LOOK = { showPath = false, accent = "F5F5F5", lineColor = "F5B731", lineWidth = 45, size = 100, glass = 0 }
local cfg = {
	version = 2, pos = {}, config = "",
	keys = { toggle = "P", menu = "RightShift", home = "", skip = "", path = "" },
}
local function copy(v)
	if type(v) ~= "table" then return v end
	local o = {}
	for k, x in pairs(v) do o[k] = copy(x) end
	return o
end
for k, v in pairs(BEHAVIOUR) do cfg[k] = copy(v) end
for k, v in pairs(LOOK) do cfg[k] = v end
local defaultKeys = table.clone(cfg.keys)
pcall(function()
	if isfile(FILE) then
		local saved = Http:JSONDecode(readfile(FILE))
		local old = saved.version ~= cfg.version
		for k, v in pairs(saved) do
			-- Settings from before version 2 had switches on by default: keep only look and keys from those
			local wanted = not old or (LOOK[k] ~= nil and k ~= "showPath") or k == "pos" or k == "keys"
			if wanted and k ~= "version" and type(v) == type(cfg[k]) then cfg[k] = v end
		end
	end
end)
for k, v in pairs(defaultKeys) do if type(cfg.keys[k]) ~= "string" then cfg.keys[k] = v end end
S.cfg = cfg
local function save() pcall(function() writefile(FILE, Http:JSONEncode(cfg)) end) end

---------------------------------------------------------------- helpers
local Quests = require(RS.Quests)
local Stats = require(RS.ClientStatCache)
local Collect = require(RS.Collectors.LocalCollect)
local HiveAct = require(RS.Activatables.Hives)
local NpcAct = require(RS.Activatables.NPCs)
local ToyAct = require(RS.Activatables.Toys)
local ShopAct = require(RS.Activatables.Shops)
local Packages = require(RS.ItemPackages)
local Events = require(RS.Events)
local EggTypes = require(RS.EggTypes)
local Actives = require(RS.PlayerActives)
local MonsterTypes = require(RS.MonsterTypes)
local BeeStats = require(RS.BeeStats)
local MonsterTools = require(RS.ClientMonsterTools)
local OsTime = require(RS.OsTime)

local TOKENS_PER_TRIP = 12 -- rough guess, only used to rank fields

-- Free things worth walking to. Anything with a cost is refused below as well.
local DISPENSERS = {
	"Wealth Clock", "Honey Dispenser", "Treat Dispenser", "Blueberry Dispenser", "Strawberry Dispenser",
	"Coconut Dispenser", "Glue Dispenser", "Stockings", "Honey Wreath", "Beesmas Feast", "Samovar",
	"Honeyday Candles", "Gingerbread House",
}

local function say(msg)
	S.status = msg
	table.insert(S.log, os.date("%X ") .. msg)
	if #S.log > 40 then table.remove(S.log, 1) end
	print("[AutoQuest] " .. msg)
end

local function skip(name, why, seconds)
	S.skips[name] = { why = why, till = os.time() + seconds }
	say(name .. ": " .. why)
end
local function skipped(name)
	local s = S.skips[name]
	if s and os.time() < s.till then return s.why end
	S.skips[name] = nil
end

local function body()
	while S.running do
		local c = lp.Character
		local h, r = c and c:FindFirstChildOfClass("Humanoid"), c and c:FindFirstChild("HumanoidRootPart")
		if h and r and h.Health > 0 then return h, r end
		task.wait(0.5)
	end
end

local function flat(a, b) return Vector2.new(a.X - b.X, a.Z - b.Z).Magnitude end
local function pollen() return lp.CoreStats.Pollen.Value end
local function capacity() return lp.CoreStats.Capacity.Value end
local function bagFull() return pollen() >= capacity() * cfg.bag / 100 end
local function above(part) return part.Position + Vector3.new(0, 3, 0) end

---------------------------------------------------------------- path line
local line = Instance.new("Folder")
line.Name = "AutoQuestPath"
line.Parent = workspace
S.line = line
local segments, drawn = {}, 0

-- Draws a line through a list of ground positions. Purely visual and only on this client.
local function drawPath(list)
	drawn = cfg.showPath and #list - 1 or 0
	for k = 1, math.max(drawn, #segments) do
		local seg = segments[k]
		if k <= drawn then
			if not seg then
				seg = Instance.new("Part")
				seg.Anchored, seg.CanCollide, seg.CanQuery, seg.CanTouch, seg.CastShadow = true, false, false, false, false
				seg.Material = Enum.Material.Neon
				seg.Parent = line
				segments[k] = seg
			end
			local a, b = list[k] + Vector3.new(0, 0.6, 0), list[k + 1] + Vector3.new(0, 0.6, 0)
			local len = (b - a).Magnitude
			if len > 0.05 then
				seg.Color = Color3.fromHex(cfg.lineColor)
				seg.Size = Vector3.new(cfg.lineWidth / 100, 0.15, len)
				seg.CFrame = CFrame.lookAt((a + b) / 2, b)
				seg.Transparency = 0.25
			else
				seg.Transparency = 1
			end
		elseif seg then
			seg.Transparency = 1
		end
	end
end
local function clearPath() drawPath({}) end
local function passed(index) -- hide everything before waypoint `index`
	for k = 1, math.min(index - 1, #segments) do segments[k].Transparency = 1 end
end

---------------------------------------------------------------- walking
-- Walk straight to a point. Returns false on timeout or when plans change.
local function step(pos, tol, timeout, tick)
	local h, r = body()
	if not h then return false end
	h:MoveTo(pos)
	local t0 = os.clock()
	while S.running and not S.replan and os.clock() - t0 < timeout do
		if h.Health <= 0 or not r.Parent then return false end
		if flat(r.Position, pos) <= tol then return true end
		if tick and tick() then return true end
		task.wait()
	end
	return false
end

local function makePath(from, to)
	local p = PFS:CreatePath({ AgentRadius = 2.5, AgentHeight = 5, AgentCanJump = true, WaypointSpacing = 6 })
	local ok = pcall(p.ComputeAsync, p, from, to)
	return ok and p.Status == Enum.PathStatus.Success and p:GetWaypoints() or nil
end

-- Last index of a near-vertical run of waypoints starting at i, or nil.
local function ladderEnd(points, i)
	if points[i].Action ~= Enum.PathWaypointAction.Jump then return nil end
	local j = i
	while points[j + 1] and flat(points[j + 1].Position, points[j].Position) <= 2.5
		and points[j + 1].Position.Y >= points[j].Position.Y - 0.5 do
		j += 1
	end
	return points[j].Position.Y - points[i].Position.Y >= 6 and j or nil
end

-- Climb the middle of the rungs next to points[i..j]. Returns nil if there are no rungs.
local function climb(points, i, j)
	local params = OverlapParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { lp.Character }
	local seen, rungs = {}, {}
	for k = i, j do
		for _, p in workspace:GetPartBoundsInRadius(points[k].Position, 5, params) do
			if not seen[p] and p.CanCollide and p.Anchored then
				seen[p] = true
				local axes = {
					{ p.Size.X, p.CFrame.RightVector }, { p.Size.Y, p.CFrame.UpVector }, { p.Size.Z, p.CFrame.LookVector },
				}
				table.sort(axes, function(a, b) return a[1] < b[1] end)
				if axes[2][1] < 2 and axes[3][1] >= 3 and math.abs(axes[3][2].Y) < 0.4 then
					table.insert(rungs, { pos = p.Position, axis = axes[3][2] })
				end
			end
		end
	end
	if #rungs < 2 then return nil end
	table.sort(rungs, function(a, b) return a.pos.Y < b.pos.Y end)

	local exit = points[math.min(j + 1, #points)].Position
	local low, axis = rungs[1].pos, rungs[1].axis
	local dir = Vector3.new(-axis.Z, 0, axis.X).Unit
	if dir:Dot(exit - low) < 0 then dir = -dir end

	step(low - dir * 4, 1.5, 3)
	local t0, bestY, lastGain = os.clock(), -math.huge, os.clock()
	while S.running and not S.replan and os.clock() - t0 < 15 do
		local h, r = body()
		if not h then return false end
		if r.Position.Y > exit.Y + 1.5 and (r.Position - rungs[#rungs].pos):Dot(dir) > 2 then return true end
		h:MoveTo(r.Position + dir * 10)
		if r.Position.Y > bestY + 0.3 then bestY, lastGain = r.Position.Y, os.clock() end
		-- Jumping while climbing lets go, so only hop when standing still at the bottom.
		if os.clock() - lastGain > 1.5 then
			if h:GetState() ~= Enum.HumanoidStateType.Climbing then h.Jump = true end
			lastGain = os.clock()
		end
		task.wait()
	end
	return false
end

-- Pathfind to a position, recomputing when stuck. Ends early, as a success, when enough() says so.
local function walkTo(pos, tol, enough)
	local function there(r) return flat(r.Position, pos) <= tol and math.abs(r.Position.Y - pos.Y) < 12 end
	for try = 1, 6 do
		local h, r = body()
		if not h or S.replan then return false end
		if there(r) then return true end
		local points = makePath(r.Position, pos)
		if points then
			local spots = {}
			for k, w in ipairs(points) do spots[k] = w.Position end
			drawPath(spots)
			local i = 2
			while i <= #points do
				if not S.running or S.replan then return false end
				passed(i - 1)
				local top = ladderEnd(points, i)
				local climbed = top and climb(points, i, top)
				if climbed then
					i = top + 1
				elseif climbed == false then
					break
				else
					if points[i].Action == Enum.PathWaypointAction.Jump then h.Jump = true end
					local reached = step(points[i].Position, 3, 2.5, enough)
					if enough and enough() then return true end
					if not reached then
						if h:GetState() ~= Enum.HumanoidStateType.Climbing then h.Jump = true end
						break
					end
					i += 1
				end
			end
		elseif try >= 3 then
			return false
		else
			h.Jump = true
			task.wait(0.7)
		end
	end
	local _, r = body()
	return r ~= nil and there(r)
end

---------------------------------------------------------------- quests and planning
local function taskText(t)
	if type(t.Description) == "string" then return t.Description end
	return tostring(t.Type) .. (t.Tag and " (" .. tostring(t.Tag) .. ")" or "")
end

local function readQuests()
	local stats, out = Stats:Get(), {}
	for _, a in ipairs(stats.Quests.Active) do
		local def = Quests:Get(a.Name)
		local ok, prog = pcall(function() return Quests:GetProgression(def.Tasks, stats, a.StartValues) end)
		if def and ok then
			local finished, sum, nextTask = 0, 0, nil
			for i, t in ipairs(def.Tasks) do
				local f = prog[i] and prog[i][1] or 0
				sum += math.clamp(f, 0, 1)
				if f >= 1 then finished += 1 elseif not nextTask then nextTask = taskText(t) end
			end
			table.insert(out, {
				name = a.Name, title = type(def.DisplayName) == "string" and def.DisplayName or a.Name,
				npc = def.NPC, tasks = def.Tasks, progress = prog, finished = finished,
				total = #def.Tasks, pct = sum / math.max(1, #def.Tasks), nextTask = nextTask,
				done = finished == #def.Tasks,
			})
		end
	end
	return out
end

local function zoneNumber(zone, name)
	local v = zone:FindFirstChild(name)
	return v and tonumber(v.Value) or 0
end

local function fields()
	local out = {}
	for _, z in workspace.FlowerZones:GetChildren() do
		if not z:FindFirstChild("PlaceType") and not z:FindFirstChild("Challenge") then table.insert(out, z) end
	end
	table.sort(out, function(a, b) return a.Name < b.Name end)
	return out
end

-- Sum over unfinished tasks of the share of the remainder that one bag would finish.
local function scoreField(zone, quests)
	local total, helps = 0, 0
	local colours = zoneNumber(zone, "Red") + zoneNumber(zone, "Blue") + zoneNumber(zone, "White")
	for _, q in ipairs(quests) do
		for i, t in ipairs(q.tasks) do
			local p = q.progress[i]
			if p and p[1] < 1 then
				local left = math.max(1, (tonumber(p[3]) or 1) - (tonumber(p[2]) or 0))
				local gain = 0
				if t.Type == "Collect Pollen" and (not t.Zone or t.Zone == zone.Name) then
					gain = capacity()
					if t.Color then gain = gain * zoneNumber(zone, t.Color) / math.max(colours, 0.01) end
				elseif t.Type == "Collect Tokens" and t.Tag == "In " .. zone.Name then
					gain = TOKENS_PER_TRIP
				elseif t.Type == "Collect Items" then
					local treat = zone:FindFirstChild("PrimaryTreat")
					if treat and treat.Value == t.Item then gain = 1 end
				end
				if gain > 0 then
					total += math.min(1, gain / left)
					helps += 1
				end
			end
		end
	end
	return total, helps
end

local function bestField(quests, from)
	local list = {}
	for _, zone in fields() do
		if not skipped(zone.Name) then
			local score, helps = scoreField(zone, quests)
			if score > 0 then table.insert(list, { zone = zone, score = score, helps = helps }) end
		end
	end
	table.sort(list, function(a, b) return a.score > b.score end)
	for _, e in ipairs(list) do
		if makePath(from, e.zone.Position + Vector3.new(0, 4, 0)) then return e.zone, e.helps end
		skip(e.zone.Name, "no walkable path", 1800)
	end
end

local function pickField(quests, from)
	if cfg.field ~= "" then
		local zone = workspace.FlowerZones:FindFirstChild(cfg.field)
		if zone and not skipped(cfg.field) and makePath(from, zone.Position + Vector3.new(0, 4, 0)) then
			local _, helps = scoreField(zone, quests)
			return zone, helps
		end
		say("can't walk to " .. cfg.field .. ", back to automatic")
		cfg.field = ""
		save()
	end
	local wanted = {}
	for _, q in ipairs(quests) do
		if not q.done and not cfg.off[q.name] then table.insert(wanted, q) end
	end
	if cfg.mode == "one" then
		table.sort(wanted, function(a, b) return a.pct > b.pct end)
		for _, q in ipairs(wanted) do
			local zone, helps = bestField({ q }, from)
			if zone then return zone, helps, q.title end
		end
		return nil
	end
	return bestField(wanted, from)
end

---------------------------------------------------------------- collecting
local function inZone(zone, pos, margin)
	local p = zone.CFrame:PointToObjectSpace(pos)
	return math.abs(p.X) < zone.Size.X / 2 - margin and math.abs(p.Z) < zone.Size.Z / 2 - margin and math.abs(p.Y) < 12
end

local function nearestToken(from, range, ignore, allowed)
	local best, dist
	for _, c in workspace.Collectibles:GetChildren() do
		if c:IsA("BasePart") and c.Transparency < 0.7 and not ignore[c] and math.abs(c.Position.Y - from.Y) < 12 then
			local d = flat(c.Position, from)
			if d < range and (not dist or d < dist) and (not allowed or allowed(c.Position)) then best, dist = c, d end
		end
	end
	return best
end

-- Pick up everything lying close by
local function loot(range, seconds)
	local ignore, t0 = {}, os.clock()
	while S.running and not S.replan and os.clock() - t0 < seconds do
		local _, r = body()
		local token = r and nearestToken(r.Position, range, ignore)
		if not token then break end
		ignore[token] = true
		step(token.Position, 2, 2.5)
	end
end

---------------------------------------------------------------- items
-- Things that can be used while standing in a field. Planters, balloons and slot items need choices, so they are not here.
local FIELD_ITEMS = {
	"Gumdrops", "Snowflake", "Coconut", "Stinger", "MagicBean", "FieldDice", "SmoothDice", "LoadedDice", "JellyBeans",
	"CloudVial", "Enzymes", "Oil", "Glue", "RedExtract", "BlueExtract", "TropicalDrink", "PurplePotion", "SuperSmoothie",
	"Glitter", "Honeysuckle", "BloomShaker", "Box-O-Frogs",
}
local BAG_ITEMS = { "Micro-Converter", "Whirligig" } -- used when the bag is full instead
local lastUse = {}

local function itemCount(name) return Stats:Get().Eggs[name] or 0 end

-- How many can be spent, after "Always keep" and quests that want you to hold on to some
local function spare(name)
	local keep = cfg.itemKeep
	for _, q in ipairs(S.quests) do
		for _, t in ipairs(q.tasks) do
			if t.Type == "Have Items" and t.Item == name then keep = math.max(keep, tonumber(t.Amount) or 0) end
		end
	end
	return math.max(0, itemCount(name) - keep)
end

local function useItem(name)
	local active = Actives.Get(name)
	if not active or spare(name) < 1 or not active:CanActivate() then return false end
	active:ClientActivate()
	lastUse[name] = os.clock()
	S.used += 1
	print("[AutoQuest] used " .. name)
	return true
end

local function useFieldItems()
	for _, name in ipairs(FIELD_ITEMS) do
		if cfg.items[name] and os.clock() - (lastUse[name] or -1e9) >= cfg.itemEvery and useItem(name) then return end
	end
end

-- Empties the bag or gets home faster. Returns true when the walk home is no longer needed.
local function useBagItems(home)
	if bagFull() and cfg.items["Micro-Converter"] and useItem("Micro-Converter") then
		say("used a Micro-Converter")
		task.wait(3)
		if not bagFull() then return true end
	end
	local _, r = body()
	if cfg.items.Whirligig and r and flat(r.Position, home.Platform.Position) > 80 and useItem("Whirligig") then
		say("used a Whirligig to get home")
		task.wait(3)
	end
	return false
end

---------------------------------------------------------------- mobs
local MOBS = {
	{ "Ladybug", "Ladybugs", "Easy. Mushroom, Clover, Strawberry." },
	{ "Rhino Beetle", "Rhino beetles", "Easy. Blue Flower, Clover, Bamboo." },
	{ "Spider", "Spider", "Medium. Spider Field." },
	{ "Mantis", "Mantises", "Medium. Pineapple, Pine Tree." },
	{ "Scorpion", "Scorpions", "Medium. Rose Field." },
	{ "Werewolf", "Werewolf", "Hard. Needs strong bees." },
}

-- Living mobs that are after this player
local function chasers()
	local out = {}
	for _, m in workspace.Monsters:GetChildren() do
		local target, h, root = m:FindFirstChild("Target"), m:FindFirstChildOfClass("Humanoid"), m:FindFirstChild("HumanoidRootPart")
		if target and h and root and h.Health > 0 and (target.Value == lp or target.Value == lp.Character) then
			local level = m:FindFirstChild("Level")
			table.insert(out, { root = root, level = level and level.Value or 1, kind = m:FindFirstChild("MonsterType") and m.MonsterType.Value or "" })
		end
	end
	return out
end

local function killTotal()
	local kills, sum = (Stats:Get().Totals or {}).Kills or {}, 0
	for _, m in ipairs(MOBS) do sum += kills[m[1]] or 0 end
	return sum
end
local killsBefore = killTotal()

local function closestIn(area, pos, margin)
	local p, half = area.CFrame:PointToObjectSpace(pos), area.Size / 2
	local x, z = math.max(half.X - margin, 1), math.max(half.Z - margin, 1)
	return area.CFrame:PointToWorldSpace(Vector3.new(math.clamp(p.X, -x, x), math.min(half.Y, 3), math.clamp(p.Z, -z, z)))
end

local function arenaOf(spawner)
	local t = spawner:FindFirstChild("Territory")
	if t and t.Value and t.Value:IsA("BasePart") and t.Value:IsDescendantOf(workspace.FlowerZones) then return t.Value end
	local best, dist
	for _, z in fields() do
		local d = (closestIn(z, spawner.Position, 0) - spawner.Position).Magnitude
		if not dist or d < dist then best, dist = z, d end
	end
	return best
end

local function mobStat(def, name, level)
	local base, bonus = def.Stats[name] or 0, def.Stats.LevelBonuses and def.Stats.LevelBonuses[name]
	if level <= 1 or not bonus then return base end
	return type(bonus) == "number" and base + bonus * (level - 1) or bonus(level)
end

-- Compares us to a group of mobs that attack together. Ours is the damage the bees do in the time
-- the group would need to knock us out, theirs is their health. Go when ours is equal or higher.
local HITS_PER_SECOND = 0.7 -- measured: 13 total attack did about 9 damage a second
local LEVEL_PENALTY = 0.75 -- guess: bees below the mob's level miss more, per level
local function matchUp(group)
	local stats, health, danger, top = Stats:Get(), 0, 0, 1
	for _, m in ipairs(group) do
		local def = MonsterTypes.Get(m.kind)
		if not def or not def.Stats then return 0, 1e9 end
		health += mobStat(def, "Health", m.level)
		danger += mobStat(def, "AttackPower", m.level) / math.max(0.5, mobStat(def, "AttackDelay", m.level))
		top = math.max(top, m.level)
	end
	local attack = 0
	for _, column in pairs(stats.Honeycomb or {}) do
		for _, bee in pairs(column) do
			if type(bee) == "table" and bee.Type then
				attack += BeeStats.GetAttack(bee, stats) * LEVEL_PENALTY ^ math.max(0, top - (bee.Lvl or 1))
			end
		end
	end
	local h = lp.Character and lp.Character:FindFirstChildOfClass("Humanoid")
	return math.floor(attack * HITS_PER_SECOND * (h and h.MaxHealth or 100) / math.max(0.1, danger)), math.ceil(health)
end
local function strongEnough(group)
	local ours, theirs = matchUp(group)
	return ours >= theirs
end

local function mobInfo(sp)
	local kind, level = sp:FindFirstChild("MonsterType"), sp:FindFirstChild("MonsterLevel")
	return { sp = sp, kind = kind and kind.Value or "", level = level and level:IsA("ValueBase") and level.Value or 1 }
end

-- Seconds until a mob is back, 0 when it is up
local function respawnIn(sp)
	local last = (Stats:Get().MonsterTimes or {})[sp.Name]
	return last and math.max(0, (MonsterTools.GetSpawnerCooldown(sp.Name) or 300) + 2 - (OsTime() - last)) or 0
end

-- Everything that would come at us along with this mob
local function groupOf(sp)
	local group = { mobInfo(sp) }
	local home = sp:FindFirstChild("Territory")
	for _, other in workspace.MonsterSpawners:GetChildren() do
		local t = other:FindFirstChild("Territory")
		if other ~= sp and home and t and t.Value == home.Value and respawnIn(other) == 0 then
			table.insert(group, mobInfo(other))
		end
	end
	return group
end
S.matchUp, S.groupOf = matchUp, groupOf
local function readySpawner()
	local h, r = body()
	if not r or h.Health < h.MaxHealth * 0.8 then return end -- heal up first
	local list = {}
	for _, sp in workspace.MonsterSpawners:GetChildren() do
		local mob = mobInfo(sp)
		if cfg.mobs[mob.kind] and not skipped("mob " .. sp.Name) and respawnIn(sp) == 0 and strongEnough(groupOf(sp)) then
			mob.dist = (sp.Position - r.Position).Magnitude
			table.insert(list, mob)
		end
	end
	table.sort(list, function(a, b) return a.dist < b.dist end)
	for _, e in ipairs(list) do
		e.arena = arenaOf(e.sp)
		e.spot = e.arena and closestIn(e.arena, e.sp.Position, 16)
		if e.spot and makePath(r.Position, e.spot + Vector3.new(0, 2, 0)) then return e end
		skip("mob " .. e.sp.Name, "no walkable path", 1800)
	end
end

-- Circle whatever is chasing us, just outside its reach, while the bees attack it.
-- Returns "clear", "none" (nothing came), "hurt" or "slow".
local function fight(arena, patience)
	local t0, lastSeen, spin, lastFlip, lastJump = os.clock(), nil, 1, 0, 0
	while S.running and not S.replan do
		local c = lp.Character
		local h, r = c and c:FindFirstChildOfClass("Humanoid"), c and c:FindFirstChild("HumanoidRootPart")
		if not h or not r or h.Health <= h.MaxHealth * cfg.retreat / 100 then return "hurt" end
		if os.clock() - t0 > 100 then return "slow" end
		Collect.Run()

		-- Push away from every mob nearby, the close ones most
		local foe, dist, push = nil, nil, Vector3.zero
		for _, f in ipairs(chasers()) do
			local away = Vector3.new(r.Position.X - f.root.Position.X, 0, r.Position.Z - f.root.Position.Z)
			local d = math.max(away.Magnitude, 1)
			if d < 90 then
				push += away / d ^ 3
				if not dist or d < dist then foe, dist = f, d end
			end
		end
		if not foe then
			if lastSeen and os.clock() - lastSeen > 1.5 then return "clear" end
			if not lastSeen and os.clock() - t0 > patience then return "none" end
		else
			lastSeen = os.clock()
			local def = MonsterTypes.Get(foe.kind)
			local reach = def and def.Stats and def.Stats.AttackRadius or 12
			-- They leap at where we stand, so never stop: mostly away when close, sideways when far
			local dir = push.Magnitude > 1e-6 and push.Unit or Vector3.xAxis
			local angle = dist < reach + 4 and 40 or dist < reach + 14 and 70 or 95
			local want = r.Position + CFrame.Angles(0, math.rad(angle) * spin, 0):VectorToWorldSpace(dir) * 14
			local goal = closestIn(arena, want, 6)
			-- Cornered: slide along the edge the other way instead of pushing into it
			if flat(goal, r.Position) < 7 then
				local side = Vector3.new(-dir.Z, 0, dir.X) * 16
				local a, b = closestIn(arena, r.Position + side, 6), closestIn(arena, r.Position - side, 6)
				goal = flat(a, foe.root.Position) > flat(b, foe.root.Position) and a or b
				if os.clock() - lastFlip > 1.5 then spin, lastFlip = -spin, os.clock() end
			end
			h:MoveTo(Vector3.new(goal.X, r.Position.Y, goal.Z))
			if dist < reach + 2 and os.clock() - lastJump > 0.8 then h.Jump, lastJump = true, os.clock() end
		end		task.wait(0.05)
	end
	return "stopped"
end

local function recover(home)
	say("low health, resting at the hive")
	walkTo(above(home.Platform), 6)
	local t0 = os.clock()
	while S.running and not S.replan and os.clock() - t0 < 60 do
		local h = body()
		if h and h.Health >= h.MaxHealth * 0.9 then return end
		task.wait(0.5)
	end
end

local function hunt(home, mob)
	say("hunting " .. mob.kind .. " in " .. mob.arena.Name)
	local before = (Stats:Get().MonsterTimes or {})[mob.sp.Name] or 0
	local function noticed()
		local _, r = body()
		if not r or not inZone(mob.arena, r.Position, 0) then return false end
		for _, f in ipairs(chasers()) do
			if flat(f.root.Position, r.Position) < 60 then return true end
		end
		return false
	end
	if not walkTo(mob.spot + Vector3.new(0, 2, 0), 8, noticed) then
		if S.running and not S.replan then skip("mob " .. mob.sp.Name, "could not reach it", 900) end
		return
	end
	say("fighting " .. mob.kind)
	local result = fight(mob.arena, 10)
	task.wait(0.5)
	if ((Stats:Get().MonsterTimes or {})[mob.sp.Name] or 0) > before then
		say("beat a " .. mob.kind)
		loot(45, 12)
	elseif result == "hurt" or result == "slow" then
		skip("mob " .. mob.sp.Name, "won last time", 600)
	elseif result == "none" or result == "clear" then
		skip("mob " .. mob.sp.Name, "did not show up", 300)
	end
	if result == "hurt" then recover(home) end
end

---------------------------------------------------------------- farming
local function farm(zone, home)
	local ignore, t0 = {}, os.clock()
	local function allowed(pos) return inZone(zone, pos, 2) end
	local function tick()
		Collect.Run()
		return bagFull()
	end
	while S.running and not S.replan and not bagFull() and os.clock() - t0 < 300 do
		local _, r = body()
		if not r then return end
		if not inZone(zone, r.Position, 0) and not walkTo(zone.Position + Vector3.new(0, 4, 0), 12) then return end
		useFieldItems()
		local after = chasers()
		for _, foe in ipairs(after) do
			if cfg.mobs[foe.kind] and strongEnough(after) then
				local result = fight(zone, 1)
				if result == "hurt" or result == "slow" then
					-- Farm somewhere else for a bit so it does not get us again
					if cfg.field ~= zone.Name then skip(zone.Name, "a mob there is too strong", 300) end
					recover(home)
					return
				end
				if result == "clear" then loot(30, 8) end
				break
			end
		end
		_, r = body()
		if not r then return end
		local token = cfg.tokens and nearestToken(r.Position, 45, ignore, allowed)
		local ground = Vector3.new(r.Position.X, zone.Position.Y + zone.Size.Y / 2 + 0.3, r.Position.Z) -- just above the flowers
		if token then
			ignore[token] = true
			drawPath({ ground, Vector3.new(token.Position.X, ground.Y, token.Position.Z) })
			step(token.Position, 2, 4, tick)
		else
			local x = (math.random() - 0.5) * (zone.Size.X - 24)
			local z = (math.random() - 0.5) * (zone.Size.Z - 24)
			local spot = zone.CFrame:PointToWorldSpace(Vector3.new(x, 0, z))
			drawPath({ ground, Vector3.new(spot.X, ground.Y, spot.Z) })
			step(spot, 3, 4, tick)
		end
	end
end

---------------------------------------------------------------- hive
local function platform(owner)
	for _, p in workspace.HivePlatforms:GetChildren() do
		local ref = p:FindFirstChild("PlayerRef")
		if ref and ref.Value == owner and p:FindFirstChild("Platform") then return p end
	end
end

local function claimHive()
	local plat = platform(nil)
	if not plat then say("no free hive in this server") return false end
	say("claiming a hive")
	if walkTo(above(plat.Platform), 6) and HiveAct.Search(lp) == plat then
		HiveAct.ButtonEffect(lp, plat)
		task.wait(2)
	end
	return platform(lp) ~= nil
end

local function convert(plat)
	say(("bag %d/%d, going to hive"):format(pollen(), capacity()))
	if not walkTo(above(plat.Platform), 6) then return end
	say("making honey")
	local t0, lastPress = os.clock(), 0
	while S.running and pollen() > 0 and os.clock() - t0 < 300 do
		local comb = lp:FindFirstChild("Honeycomb")
		local phase = comb and comb.Value and comb.Value:FindFirstChild("Phase")
		-- Only press while idle: pressing again would stop the conversion.
		if phase and phase.Value == "Idle" and os.clock() - lastPress > 4 and HiveAct.Search(lp) == plat then
			lastPress = os.clock()
			HiveAct.ButtonEffect(lp, plat)
		end
		task.wait(0.5)
	end
	if pollen() <= 0 then S.trips += 1 end
end

---------------------------------------------------------------- NPCs
local function presentWanted()
	for _, q in ipairs(readQuests()) do
		for i, t in ipairs(cfg.off[q.name] and {} or q.tasks) do
			local p = q.progress[i]
			if (t.Type == "Give Presents" or t.Type == "Deliver Presents") and p and p[1] < 1 then return true end
		end
	end
	return false
end

-- Which choice to click: hand over a present if a quest needs it, otherwise just talk.
-- Nothing for questions we don't know, since some choices spend things.
local function chooseOption(frame)
	local talkTo, present
	for i = 1, 3 do
		local b = frame:FindFirstChild("Option" .. i)
		if b and b.Visible and b.TextTransparency < 0.5 then
			if b.Text:find("Talk to ", 1, true) then talkTo = talkTo or b end
			if b.Text:find("Give Present", 1, true) then present = present or b end
		end
	end
	return present and presentWanted() and present or talkTo
end
S.chooseOption = chooseOption

-- Opens the dialogue and clicks through it. Returns false after leaving a question it doesn't know.
local function talk(npc)
	local active = lp.PlayerGui.Camera.Controllers.NPC.ActiveNPC
	local gui = lp.PlayerGui.ScreenGui.NPC
	if NpcAct.Search(lp) ~= npc then return true end
	if active.Value ~= npc then NpcAct.ButtonEffect(lp, npc) end
	task.wait(1.5)
	local t0, picks, known = os.clock(), 0, true
	while S.running and active.Value == npc and os.clock() - t0 < 60 do
		if gui.OptionFrame.Visible then
			local pick = picks < 3 and chooseOption(gui.OptionFrame)
			if pick then
				picks += 1
				say("picking: " .. pick.Text:gsub("^%W+", ""))
				task.wait(0.4) -- the game ignores clicks right after the choices appear
				firesignal(pick.MouseButton1Click)
				task.wait(0.6)
			else
				say(npc.Name .. " asks something new, answer it or I'll move on")
				local asked = os.clock()
				while S.running and active.Value == npc and gui.OptionFrame.Visible and os.clock() - asked < 15 do task.wait(0.5) end
				if gui.OptionFrame.Visible then known = false break end
			end
		else
			firesignal(gui.ButtonOverlay.MouseButton1Click)
			task.wait(0.4)
		end
	end
	-- Close a chat that is still open. Going back to the default camera also gives back camera and movement.
	if S.running and active.Value == npc then
		active.Value = nil
		lp.PlayerGui.Camera.CamState.Value = "Default"
	end
	return known
end
local function stillActive(name)
	for _, a in ipairs(Stats:Get().Quests.Active) do if a.Name == name then return true end end
	return false
end

local function turnIn(q)
	local npc = workspace.NPCs:FindFirstChild(q.npc)
	local plat = npc and npc:FindFirstChild("Platform")
	if not plat then skip(q.name, "NPC not found", 3600) return end
	say("turning in " .. q.title .. " to " .. q.npc)
	if not walkTo(plat.Position + Vector3.new(0, 3, 0), 7) then
		if S.running and not S.replan then skip(q.name, "could not walk to " .. q.npc, 1800) end
		return
	end
	local before = readQuests()
	-- The first talk can be an intro rather than the hand-in.
	for _ = 1, 3 do
		if not S.running or not stillActive(q.name) then break end
		if not talk(npc) then skip(q.name, q.npc .. " asked something new", 600) break end
		task.wait(2)
	end
	-- One chat can hand in a different finished quest, so count whatever left the list.
	for _, b in ipairs(before) do
		if b.done and not stillActive(b.name) then
			table.insert(S.turnedIn, b.title)
			say("completed " .. b.title)
		end
	end
	if not stillActive(q.name) then
		if cfg.acceptNew then talk(npc) end
	elseif S.running and not skipped(q.name) then
		skip(q.name, q.npc .. " would not take it", 7200)
	end
end

S.turnIn = turnIn

---------------------------------------------------------------- dispensers
local function isFree(toy)
	return not (toy:FindFirstChild("CostType") or toy:FindFirstChild("CostAmount") or toy:FindFirstChild("TicketCost"))
end

local function readyDispenser()
	for _, name in ipairs(DISPENSERS) do
		local toy = workspace.Toys:FindFirstChild(name)
		if toy and toy:FindFirstChild("Platform") and isFree(toy) and not skipped(name) then
			-- Third result is true when on cooldown or when requirements aren't met.
			local ok, _, _, blocked = pcall(ToyAct.ButtonText, lp, toy)
			if ok and not blocked then
				local _, r = body()
				if r and makePath(r.Position, above(toy.Platform)) then return toy end
				skip(name, "no walkable path", 1800)
			end
		end
	end
end

local function useDispenser(toy)
	say("free pickup: " .. toy.Name)
	if not walkTo(above(toy.Platform), 7) then
		if S.running and not S.replan then skip(toy.Name, "could not reach it", 1800) end
		return
	end
	if ToyAct.Search(lp) ~= toy then skip(toy.Name, "not usable here", 1800) return end
	ToyAct.ButtonEffect(lp, toy)
	skip(toy.Name, "used", 60) -- its real cooldown takes over after this
	table.insert(S.dispensed, toy.Name)
	task.wait(1.5)
	loot(25, 10)
end

---------------------------------------------------------------- shopping and hatching
-- Upgrades in order. Items that are barely better than the one before are left out on purpose.
local GEAR = {
	{ "Canister", "Mega-Jug", "Compressor", "Elite Barrel", "Port-O-Hive" },
	{ "Super-Scooper", "Electro-Magnet", "Scissors", "Honey Dipper" },
}
local GEAR_SHOPS = { "BasicShop", "ProShop" }

local function packOf(item)
	local amount = item:FindFirstChild("ItemAmount")
	return { Category = item.ItemCategory.Value, Type = item.ItemType.Value, Amount = amount and amount.Value or nil }
end

-- Honey price, or nil if it can't be bought or costs anything besides honey.
local function honeyPrice(pack)
	local stats = Stats:Get()
	if not Packages.CanPurchase(pack, stats) or not Packages.CanGive(pack, stats) then return nil end
	local cost = Packages.GetCost(pack, stats)
	if type(cost) ~= "table" then return nil end
	local total = 0
	for _, c in ipairs(cost[1] and cost or { cost }) do
		if c.Category ~= "Honey" or type(c.Amount) ~= "number" then return nil end
		total += c.Amount
	end
	return total
end

local function findItem(shops, kind)
	for _, name in ipairs(shops) do
		local shop = workspace.Shops:FindFirstChild(name)
		for _, item in ipairs(shop and shop.Items:GetChildren() or {}) do
			local t = item:FindFirstChild("ItemType")
			if t and t.Value == kind then return shop, item end
		end
	end
end

local function emptyCell()
	local comb = lp:FindFirstChild("Honeycomb")
	local cells = comb and comb.Value and comb.Value:FindFirstChild("Cells")
	local best, rank
	for _, c in ipairs(cells and cells:GetChildren() or {}) do
		if c.CellType.Value == "Empty" and not c.CellLocked.Value then
			local n = c.CellY.Value * 100 + c.CellX.Value
			if not rank or n < rank then best, rank = c, n end
		end
	end
	return best
end

local function eggCount() return Stats:Get().Eggs.Basic or 0 end

-- Cheapest thing worth having next: bag, tool or egg.
local function nextPurchase()
	local best
	local function consider(shop, item, label)
		if not shop or skipped("buy " .. label) then return end
		local pack = packOf(item)
		local price = honeyPrice(pack)
		if price and price > 0 and (not best or price < best.price) then
			best = { shop = shop, pack = pack, price = price, label = label }
		end
	end
	if cfg.buyGear then
		local stats = Stats:Get()
		for _, ladder in ipairs(GEAR) do
			local from = 1
			for i, kind in ipairs(ladder) do
				if table.find(stats.Accessories or {}, kind) or table.find(stats.Collectors or {}, kind) then from = i + 1 end
			end
			for i = from, #ladder do
				if not skipped("buy " .. ladder[i]) then
					local shop, item = findItem(GEAR_SHOPS, ladder[i])
					consider(shop, item, ladder[i])
					break
				end
			end
		end
	end
	if cfg.buyEggs and emptyCell() and eggCount() == 0 then
		local shop, item = findItem({ "EggDispenser" }, "Basic")
		consider(shop, item, "Basic Egg")
	end
	return best
end

local function honeyNow() return lp.CoreStats.Honey.Value end

local function buy(want)
	local floor = want.shop:FindFirstChild("Floor") or want.shop:FindFirstChild("Terrain")
	if floor and floor:IsA("ObjectValue") then floor = floor.Value end
	if not floor then skip("buy " .. want.label, "shop not found", 1800) return end
	say("buying " .. want.label .. " for " .. want.price .. " honey")
	walkTo(floor.Position + Vector3.new(0, 3, 0), 5)
	if not S.running or S.replan then return end
	if ShopAct.Search(lp) ~= want.shop then skip("buy " .. want.label, "could not reach the shop", 1800) return end
	-- Check again at the counter: the price or the balance may have changed on the way.
	local price = honeyPrice(want.pack)
	if not price or price > want.price or price > honeyNow() then return end
	if not Events.ClientCall("ItemPackageEvent", "Purchase", want.pack) then
		skip("buy " .. want.label, "the shop refused", 1800)
		return
	end
	Stats:Update()
	table.insert(S.bought, want.label)
	say("bought " .. want.label)
	task.wait(1)
	if want.pack.Category ~= "Eggs" and not Packages.PlayerHasEquipped(want.pack, Stats:Get()) then
		if Events.ClientCall("ItemPackageEvent", "Equip", want.pack) then
			want.pack.Mute = false
			Packages.Equip(want.pack, Stats:Get())
		end
	end
end

local function eggToHatch()
	if cfg.hatch and eggCount() > 0 then return "Basic" end
	if cfg.hatchSpecial then
		for _, name in ipairs({ "Silver", "Gold", "Diamond" }) do
			if itemCount(name) > 0 then return name end
		end
	end
end

local function applyHive(egg, left, comb, seen, uses)
	Stats:Set({ "Eggs", egg }, left)
	Stats:Set("DiscoveredBees", seen)
	Stats:Set("Honeycomb", comb)
	Stats:Set({ "Totals", "EggUses" }, uses)
	require(RS.GateManager).UpdateGateColors()
end

local function weakestBee(kind)
	local x, y, low
	for cx, column in pairs(Stats:Get().Honeycomb or {}) do
		for cy, bee in pairs(column) do
			if type(bee) == "table" and bee.Type and (not kind or bee.Type == kind) and (not low or (bee.Lvl or 1) < low) then
				x, y, low = tonumber((tostring(cx):gsub("%D", ""))), tonumber((tostring(cy):gsub("%D", ""))), bee.Lvl or 1
			end
		end
	end
	return x, y
end

-- Gives something to the weakest bee (of one kind, if asked). Returns how many were used.
local function giveBee(home, name, amount, kind)
	local x, y = weakestBee(kind)
	if not x or amount < 1 or not walkTo(above(home.Platform), 6) then return 0 end
	say("giving " .. amount .. " " .. name .. " to the weakest bee")
	local left, ok, comb, seen, uses = Events.ClientCall("ConstructHiveCellFromEgg", x, y, name, amount, false, nil)
	if not ok then skip("feeding", "the hive refused", 600) return 0 end
	applyHive(name, left, comb, seen, uses)
	S.used += amount
	task.wait(1)
	return amount
end

---------------------------------------------------------------- items for quests
local budget = {} -- uses still allowed per task, so a slow progress update can never waste items

-- First quest task that can be moved on with an item we own
local function questItem(quests)
	for _, q in ipairs(quests) do
		for i, t in ipairs(cfg.off[q.name] and {} or q.tasks) do
			local p = q.progress[i]
			local name = t.Type == "Use Items" and t.Item or t.Type == "Feed Treats" and "Treat" or t.Type == "Use Gumdrops" and "Gumdrops"
			if name and p and p[1] < 1 then
				local key = q.name .. "/" .. i
				budget[key] = budget[key] or math.ceil((tonumber(p[3]) or 1) - (tonumber(p[2]) or 0))
				local amount = math.min(budget[key], spare(name))
				local def = EggTypes.Get(name)
				local how = name == "RoyalJelly" and "jelly" or def and def.TreatValue and "treat"
					or (table.find(FIELD_ITEMS, name) or table.find(BAG_ITEMS, name)) and "field"
				-- Royal Jelly replaces the bee for good, so only a plain Basic Bee may get it
				if how == "jelly" and not weakestBee("Basic") then how = nil end
				if name == "Micro-Converter" and pollen() <= 0 then how = nil end
				if how and amount > 0 and not skipped("item " .. name) and not (how ~= "field" and skipped("feeding")) then
					return { key = key, name = name, amount = amount, how = how, title = q.title }
				end
			end
		end
	end
end

local function useQuestItem(home, job)
	say("using " .. job.name .. " for " .. job.title)
	local used = 0
	if job.how == "treat" then
		used = giveBee(home, job.name, job.amount)
	elseif job.how == "jelly" then
		used = giveBee(home, job.name, 1, "Basic")
	else
		local _, r = body()
		if not r then return end
		local near, dist
		for _, z in fields() do
			local d = flat(z.Position, r.Position)
			if (not dist or d < dist) and (inZone(z, r.Position, 0) or makePath(r.Position, z.Position + Vector3.new(0, 4, 0))) then near, dist = z, d end
		end
		if not near or not inZone(near, r.Position, 0) and not walkTo(near.Position + Vector3.new(0, 4, 0), 12) then
			if S.running and not S.replan then skip("item " .. job.name, "no field to use it in", 600) end
			return
		end
		local t0 = os.clock()
		while S.running and not S.replan and used < job.amount and os.clock() - t0 < 60 do
			if useItem(job.name) then used += 1 end
			task.wait(1)
		end
		if used == 0 and S.running and not S.replan then skip("item " .. job.name, "still on cooldown", 120) end
	end
	budget[job.key] -= used
	Stats:Update()
end
S.questItem, S.useQuestItem = questItem, useQuestItem
local function hatch(home, cell, egg)
	say("hatching a " .. egg .. " Egg")
	if not walkTo(above(home.Platform), 6) then return end
	local x, y = cell.CellX.Value, cell.CellY.Value
	local left, ok, comb, seen, uses = Events.ClientCall("ConstructHiveCellFromEgg", x, y, egg, 1, false, nil)
	if not ok then skip("hatching", "the hive refused", 600) return end
	applyHive(egg, left, comb, seen, uses)
	S.hatched += 1
	task.wait(1)
	say("hatched " .. tostring(cell.CellType.Value):gsub("Bee$", " Bee"))
end

---------------------------------------------------------------- main loop
local fails = {}
local function anythingOn()
	for k, v in pairs(BEHAVIOUR) do
		if v == false and cfg[k] then return true end
	end
	return next(cfg.mobs) ~= nil
end

local function rest(message)
	if S.status ~= message then say(message) end
	for _ = 1, 10 do
		if not S.running or S.replan then return end
		task.wait(1)
	end
end

local function cycle()
	S.replan = false
	if not anythingOn() and not S.goHome then
		rest("nothing is on yet, pick something in Auto")
		return
	end
	local home = platform(lp)
	if not home then
		if not claimHive() then task.wait(5) end
		return
	end
	if S.goHome or bagFull() then
		S.goHome = false
		if pollen() > 0 then
			if not useBagItems(home) then convert(home) end
			return
		end
	end

	local quests = readQuests()
	if cfg.turnIn then
		for _, q in ipairs(quests) do
			if q.done and not cfg.off[q.name] and not skipped(q.name) then turnIn(q) return end
		end
	end
	local egg = not skipped("hatching") and eggToHatch()
	local cell = egg and emptyCell()
	if cell then hatch(home, cell, egg) return end
	local job = cfg.questItems and questItem(quests)
	if job then useQuestItem(home, job) return end
	if cfg.feed and spare("Treat") > 0 and not skipped("feeding") then giveBee(home, "Treat", spare("Treat")) return end
	local want = nextPurchase()
	S.want = want
	if want and want.price <= honeyNow() then buy(want) return end
	if cfg.dispensers then
		local toy = readyDispenser()
		if toy then useDispenser(toy) return end
	end

	local mob = readySpawner()
	if mob then hunt(home, mob) return end
	if not cfg.farm then
		local h = body()
		local hurt = next(cfg.mobs) and h and h.Health < h.MaxHealth * 0.8
		rest(hurt and "healing before the next hunt" or "waiting for something to do")
		return
	end

	local zone, helps, only = pickField(quests, above(home.Platform))
	if not zone then
		say("nothing to walk to right now, checking again soon")
		for _ = 1, 30 do
			if not S.running or S.replan then return end
			task.wait(1)
		end
		return
	end
	S.plan = { field = zone.Name, helps = helps, only = only }
	say("walking to " .. zone.Name)
	if walkTo(zone.Position + Vector3.new(0, 4, 0), 14) then
		fails[zone.Name] = nil
		say("collecting in " .. zone.Name)
		farm(zone, home)
	elseif S.running and not S.replan then
		fails[zone.Name] = (fails[zone.Name] or 0) + 1
		if fails[zone.Name] >= 3 then
			fails[zone.Name] = nil
			skip(zone.Name, "kept getting stuck", 900)
		end
	end
end

local function start()
	S.running = true
	if S.working then return end
	S.working = true
	task.spawn(function()
		while S.running and S.alive do
			local ok, err = pcall(cycle)
			clearPath()
			if not ok then
				say("error: " .. tostring(err))
				S.running = false
			end
			task.wait(0.3)
		end
		S.working = false
		if S.alive and not S.status:find("^error") then say("stopped") end
	end)
end

local function stop()
	S.running = false
	local c = lp.Character
	local h, r = c and c:FindFirstChildOfClass("Humanoid"), c and c:FindFirstChild("HumanoidRootPart")
	if h and r then h:MoveTo(r.Position) end
end
S.start, S.stop = start, stop

---------------------------------------------------------------- menu (styled after Roster)
local function buildMenu()
	local C = {
		ground = Color3.fromHex("0A0A0A"), panel = Color3.fromHex("111111"), island = Color3.fromHex("141414"),
		field = Color3.fromHex("191919"), raised = Color3.fromHex("222222"), edge = Color3.fromHex("6E6E6E"),
		ink = Color3.fromHex("EDEDED"), soft = Color3.fromHex("B0B0B0"), faint = Color3.fromHex("949494"),
		accent = Color3.fromHex("F5F5F5"), onAccent = Color3.fromHex("0A0A0A"), white = Color3.new(1, 1, 1),
		good = Color3.fromHex("4ADE80"), busy = Color3.fromHex("60A5FA"), attention = Color3.fromHex("FB923C"),
	}
	local FACES = { "7AB0FF", "C8F04B", "5EE0C1", "FB9A5B", "B69CFF", "FF8FB3", "FFD166" }
	local LINE, HOVER, PICKED = 0.89, 0.93, 0.91 -- transparency of white over the panel

	local FAMILY = "rbxasset://fonts/families/BuilderSans.json"
	local BODY = Font.new(FAMILY, Enum.FontWeight.Regular)
	local MEDIUM = Font.new(FAMILY, Enum.FontWeight.Medium)
	local SEMI = Font.new(FAMILY, Enum.FontWeight.SemiBold)
	local MONO = Font.fromEnum(Enum.Font.RobotoMono)

	local function make(class, parent, props)
		local o = Instance.new(class)
		if o:IsA("GuiObject") then o.BorderSizePixel = 0 end
		if o:IsA("Frame") then o.BackgroundTransparency = 1 end
		if o:IsA("TextLabel") or o:IsA("TextButton") then
			o.FontFace, o.TextSize, o.TextColor3, o.BackgroundTransparency = BODY, 15, C.ink, 1
			if o:IsA("TextLabel") then
				o.TextXAlignment, o.TextTruncate = Enum.TextXAlignment.Left, Enum.TextTruncate.AtEnd
			else
				o.AutoButtonColor = false
			end
		end
		for k, v in pairs(props or {}) do o[k] = v end
		o.Parent = parent
		return o
	end
	local function round(o, px) make("UICorner", o, { CornerRadius = UDim.new(0, px) }) return o end
	local function outline(o, color, transparency, width)
		return make("UIStroke", o, {
			Color = color or C.white, Transparency = transparency or LINE, Thickness = width or 1,
			ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
		})
	end
	local function fill(color) return { BackgroundColor3 = color, BackgroundTransparency = 0 } end
	local function box(parent, color, px, props)
		local o = round(make("Frame", parent, fill(color)), px)
		for k, v in pairs(props or {}) do o[k] = v end
		return o
	end
	local function hoverable(b, idle)
		b.BackgroundColor3 = C.white
		b.MouseEnter:Connect(function() b.BackgroundTransparency = HOVER end)
		b.MouseLeave:Connect(function() b.BackgroundTransparency = idle and idle() or 1 end)
	end

	local W, H = 476, 490
	local gui = make("ScreenGui", lp:WaitForChild("PlayerGui"), {
		Name = "AutoQuestMenu", ResetOnSpawn = false, DisplayOrder = 50, ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	})
	S.gui = gui
	local scale = math.clamp(workspace.CurrentCamera.ViewportSize.Y / 860, 0.7, 1)

	local win = box(gui, C.ground, 16, { Size = UDim2.fromOffset(W, H), AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 14, 1, -14), Active = true })
	local winScale = make("UIScale", win, { Scale = scale })
	outline(win)
	local glass = { win } -- surfaces that follow the see-through setting

	local pill = round(make("TextButton", gui, {
		Size = UDim2.fromOffset(134, 44), AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 14, 1, -14), Visible = false,
		BackgroundColor3 = C.island, BackgroundTransparency = 0, Text = "",
	}), 22)
	local pillScale = make("UIScale", pill, { Scale = scale })
	outline(pill)
	local pillDot = box(pill, C.good, 4, { Size = UDim2.fromOffset(8, 8), Position = UDim2.new(0, 18, 0.5, -4) })
	make("TextLabel", pill, { Text = "Auto Quest", FontFace = SEMI, Position = UDim2.fromOffset(36, 0), Size = UDim2.new(1, -40, 1, 0) })

	local function setShown(on) win.Visible, pill.Visible = on, not on end
	pill.MouseButton1Click:Connect(function() setShown(true) end)

	-- Title bar: name, tab island, hide button
	local head = make("Frame", win, { Size = UDim2.new(1, 0, 0, 56), Active = true })
	make("TextLabel", head, { Text = "Auto Quest", FontFace = SEMI, Position = UDim2.fromOffset(16, 6), Size = UDim2.fromOffset(76, 44) })
	local hideBtn = round(make("TextButton", head, { Text = "", Size = UDim2.fromOffset(32, 32), Position = UDim2.new(1, -42, 0, 12) }), 16)
	hoverable(hideBtn)
	box(hideBtn, C.soft, 1, { Size = UDim2.fromOffset(11, 2), Position = UDim2.new(0.5, -5, 0.5, -1) })
	hideBtn.MouseButton1Click:Connect(function() setShown(false) end)

	local island = box(head, C.island, 22, {
		Size = UDim2.fromOffset(0, 44), AutomaticSize = Enum.AutomaticSize.X,
		AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 26, 0, 6),
	})
	outline(island)
	table.insert(glass, island)
	make("UIPadding", island, { PaddingLeft = UDim.new(0, 4), PaddingRight = UDim.new(0, 4), PaddingTop = UDim.new(0, 4) })
	make("UIListLayout", island, { FillDirection = Enum.FillDirection.Horizontal, SortOrder = Enum.SortOrder.LayoutOrder })

	-- Small icons drawn from frames, so nothing has to be downloaded
	local function icon(parent, kind)
		local holder = make("Frame", parent, { Size = UDim2.fromOffset(16, 16), LayoutOrder = 1 })
		local parts = {}
		local function part(x, y, w, h, px)
			table.insert(parts, box(holder, C.soft, px or 1, { Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h) }))
		end
		if kind == "Status" then
			part(1, 9, 3, 6) part(6, 2, 3, 13) part(11, 6, 3, 9)
		elseif kind == "Auto" then
			part(7, 0, 2, 7) part(3, 3, 2, 3) part(11, 3, 2, 3) part(1, 6, 2, 6) part(13, 6, 2, 6) part(3, 12, 2, 2) part(11, 12, 2, 2) part(5, 14, 6, 2)
		elseif kind == "Quests" then
			for i = 0, 2 do part(1, 2 + i * 5, 3, 3, 2) part(6, 2.5 + i * 5, 9, 2) end
		elseif kind == "Fields" then
			part(1, 1, 6, 6, 2) part(9, 1, 6, 6, 2) part(1, 9, 6, 6, 2) part(9, 9, 6, 6, 2)
		else
			part(0, 4, 16, 2) part(0, 10, 16, 2) part(9, 2, 6, 6, 3) part(2, 8, 6, 6, 3)
		end
		return function(color) for _, p in ipairs(parts) do p.BackgroundColor3 = color end end
	end

	-- Page header, shared by every tab
	local pageTitle = make("TextLabel", win, { FontFace = SEMI, TextSize = 25, Position = UDim2.fromOffset(20, 66), Size = UDim2.new(1, -140, 0, 28) })
	local pageHint = make("TextLabel", win, { TextSize = 14, TextColor3 = C.soft, Position = UDim2.fromOffset(20, 94), Size = UDim2.new(1, -140, 0, 18) })
	local runBtn = round(make("TextButton", win, {
		FontFace = SEMI, TextSize = 15, TextColor3 = C.onAccent, BackgroundColor3 = C.accent, BackgroundTransparency = 0,
		Size = UDim2.fromOffset(86, 36), Position = UDim2.new(1, -106, 0, 70),
	}), 18)
	runBtn.MouseButton1Click:Connect(function() if S.running then stop() else start() end end)

	local pages, tabs, current = {}, {}, "Status"
	local refreshQuests, refreshFields, refreshAuto
	local function showTab(name)
		current = name
		for n, p in pairs(pages) do
			local on = n == name
			p.Visible = on
			tabs[n].button.BackgroundTransparency = on and 0 or 1
			tabs[n].button.BackgroundColor3 = on and C.accent or C.white
			tabs[n].label.Visible = on
			tabs[n].tint(on and C.onAccent or C.soft)
		end
		pageTitle.Text = name
		if name == "Quests" then refreshQuests() elseif name == "Fields" then refreshFields() elseif name == "Auto" then refreshAuto() end
	end
	for i, name in ipairs({ "Status", "Auto", "Quests", "Fields", "Settings" }) do
		local b = round(make("TextButton", island, { Text = "", Size = UDim2.fromOffset(0, 36), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = i }), 18)
		make("UIPadding", b, { PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 12) })
		make("UIListLayout", b, {
			FillDirection = Enum.FillDirection.Horizontal, VerticalAlignment = Enum.VerticalAlignment.Center,
			SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 8),
		})
		tabs[name] = {
			button = b, tint = icon(b, name),
			label = make("TextLabel", b, {
				Text = name, FontFace = SEMI, TextColor3 = C.onAccent, LayoutOrder = 2, TextTruncate = Enum.TextTruncate.None,
				Size = UDim2.fromOffset(0, 18), AutomaticSize = Enum.AutomaticSize.X,
			}),
		}
		b.MouseEnter:Connect(function() if current ~= name then tabs[name].tint(C.ink) end end)
		b.MouseLeave:Connect(function() if current ~= name then tabs[name].tint(C.soft) end end)
		b.MouseButton1Click:Connect(function() showTab(name) end)

		pages[name] = make("ScrollingFrame", win, {
			Position = UDim2.fromOffset(18, 124), Size = UDim2.new(1, -28, 1, -140), BackgroundTransparency = 1,
			ScrollBarThickness = 5, ScrollBarImageColor3 = C.white, ScrollBarImageTransparency = 0.82,
			CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
		})
		make("UIListLayout", pages[name], { Padding = UDim.new(0, 10), SortOrder = Enum.SortOrder.LayoutOrder })
		make("UIPadding", pages[name], { PaddingLeft = UDim.new(0, 2), PaddingTop = UDim.new(0, 2), PaddingBottom = UDim.new(0, 4) })
	end

	-- The dot with a count at the end of the island: green while running, click for the quests
	local countBtn = round(make("TextButton", island, { Text = "", Size = UDim2.fromOffset(44, 36), LayoutOrder = 9 }), 18)
	hoverable(countBtn)
	local countDot = box(countBtn, C.good, 4, { Size = UDim2.fromOffset(7, 7), Position = UDim2.new(0, 11, 0.5, -3) })
	local countText = make("TextLabel", countBtn, { FontFace = SEMI, Position = UDim2.fromOffset(24, 0), Size = UDim2.new(1, -24, 1, 0), TextTruncate = Enum.TextTruncate.None })
	countBtn.MouseButton1Click:Connect(function() showTab("Quests") end)

	-- Shared pieces
	local FULL = UDim2.new(1, -12, 0, 0)
	local function section(page, order, title)
		make("TextLabel", page, { Text = title, FontFace = SEMI, TextSize = 17, Size = UDim2.new(1, -12, 0, 24), LayoutOrder = order })
	end
	local function card(page, order)
		local c = box(page, C.panel, 16, { Size = FULL, AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = order })
		outline(c)
		table.insert(glass, c)
		make("UIPadding", c, { PaddingLeft = UDim.new(0, 4), PaddingRight = UDim.new(0, 4), PaddingTop = UDim.new(0, 4), PaddingBottom = UDim.new(0, 4) })
		make("UIListLayout", c, { SortOrder = Enum.SortOrder.LayoutOrder })
		return c
	end
	local function rule(row)
		return make("Frame", row, { BackgroundColor3 = C.white, BackgroundTransparency = LINE, Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -24, 0, 1) })
	end
	local function switch(row)
		local track = box(row, C.raised, 12, { Size = UDim2.fromOffset(40, 24), AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0) })
		local edge = outline(track, C.edge, 0, 1.5)
		local thumb = box(track, C.soft, 8, { Size = UDim2.fromOffset(16, 16), Position = UDim2.fromOffset(4, 4) })
		return function(on)
			track.BackgroundColor3 = on and C.accent or C.raised
			edge.Enabled = not on
			thumb.BackgroundColor3 = on and C.onAccent or C.soft
			thumb.Position = UDim2.fromOffset(on and 20 or 4, 4)
		end
	end

	-- Status page
	local nowCard = card(pages.Status, 1)
	local now = make("Frame", nowCard, { Size = UDim2.new(1, 0, 0, 60) })
	local nowDot = box(now, C.good, 4, { Size = UDim2.fromOffset(8, 8), Position = UDim2.fromOffset(14, 18) })
	local statusText = make("TextLabel", now, { FontFace = SEMI, TextSize = 16, Position = UDim2.fromOffset(32, 11), Size = UDim2.new(1, -44, 0, 20) })
	local planText = make("TextLabel", now, { TextSize = 14, TextColor3 = C.soft, Position = UDim2.fromOffset(32, 32), Size = UDim2.new(1, -44, 0, 18) })
	section(pages.Status, 2, "This session")
	local statCard, statRows = card(pages.Status, 3), {}
	for i, name in ipairs({ "Bag", "Honey made", "Honey per hour", "Saving for", "Bought", "Eggs hatched", "Quests turned in", "Mobs beaten", "Items used", "Free pickups", "Trips", "Running for" }) do
		local row = make("Frame", statCard, { Size = UDim2.new(1, 0, 0, 34), LayoutOrder = i })
		if i > 1 then rule(row) end
		make("TextLabel", row, { Text = name, TextColor3 = C.soft, Position = UDim2.fromOffset(12, 0), Size = UDim2.new(0.45, 0, 1, 0) })
		statRows[name] = make("TextLabel", row, { FontFace = MONO, TextSize = 13, Position = UDim2.new(0.45, 0, 0, 0), Size = UDim2.new(0.55, -12, 1, 0), TextXAlignment = Enum.TextXAlignment.Right })
	end
	local keyHint = make("TextLabel", pages.Status, { TextSize = 14, TextColor3 = C.faint, Size = UDim2.new(1, -12, 0, 20), LayoutOrder = 4 })

	-- Quests page: rows like Roster's account list, the switch includes or ignores a quest
	local questCard, questRows = card(pages.Quests, 1), {}
	local function faceColor(name)
		local sum = 0
		for i = 1, #name do sum += name:byte(i) end
		return Color3.fromHex(FACES[sum % #FACES + 1])
	end
	function refreshQuests()
		local live = {}
		for order, q in ipairs(S.quests) do
			live[q.name] = true
			local row = questRows[q.name]
			if not row then
				local b = round(make("TextButton", questCard, { Size = UDim2.new(1, 0, 0, 58), Text = "" }), 12)
				hoverable(b)
				local who = tostring(q.npc)
				local face = box(b, faceColor(who), 16, { Size = UDim2.fromOffset(32, 32), Position = UDim2.fromOffset(12, 13) })
				make("TextLabel", face, { Text = who:sub(1, 1), FontFace = SEMI, TextColor3 = C.onAccent, Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center })
				row = {
					button = b, face = face, rule = rule(b), set = switch(b),
					title = make("TextLabel", b, { FontFace = SEMI, Position = UDim2.fromOffset(56, 10), Size = UDim2.new(1, -190, 0, 19) }),
					note = make("TextLabel", b, { FontFace = MONO, TextSize = 12, TextColor3 = C.soft, Position = UDim2.fromOffset(56, 30), Size = UDim2.new(1, -190, 0, 16) }),
					dot = box(b, C.busy, 4, { Size = UDim2.fromOffset(7, 7), Position = UDim2.new(1, -124, 0.5, -3) }),
					state = make("TextLabel", b, { TextSize = 14, TextColor3 = C.soft, Position = UDim2.new(1, -110, 0, 0), Size = UDim2.new(0, 52, 1, 0) }),
				}
				questRows[q.name] = row
				b.MouseButton1Click:Connect(function()
					cfg.off[q.name] = not cfg.off[q.name] and true or nil
					S.replan = true
					save()
					refreshQuests()
				end)
			end
			local off, why = cfg.off[q.name], skipped(q.name)
			row.button.LayoutOrder, row.rule.Visible = order, order > 1
			row.title.Text = q.title
			row.title.TextColor3 = off and C.faint or C.ink
			row.face.BackgroundTransparency = off and 0.6 or 0
			row.note.Text = q.done and (why or "Turn in to " .. tostring(q.npc)) or q.nextTask or ""
			row.state.Text = off and "Off" or q.done and (why and "Stuck" or "Ready") or math.floor(q.pct * 100) .. "%"
			row.dot.BackgroundColor3 = off and C.edge or q.done and (why and C.attention or C.good) or C.busy
			row.set(not off)
		end
		for name, row in pairs(questRows) do
			if not live[name] then row.button:Destroy() questRows[name] = nil end
		end
	end

	-- Fields page: two columns of tiles, one can be picked
	local grid = make("Frame", pages.Fields, { Size = FULL, AutomaticSize = Enum.AutomaticSize.Y })
	make("UIGridLayout", grid, { CellSize = UDim2.new(0.5, -5, 0, 58), CellPadding = UDim2.fromOffset(8, 8), SortOrder = Enum.SortOrder.LayoutOrder })
	make("UIPadding", grid, { PaddingLeft = UDim.new(0, 1), PaddingTop = UDim.new(0, 1), PaddingBottom = UDim.new(0, 1) })
	local tiles = {}
	function refreshFields()
		for name, t in pairs(tiles) do
			local on = cfg.field == name
			t.button.BackgroundTransparency = on and PICKED or 1
			t.edge.Color, t.edge.Transparency = on and C.edge or C.white, on and 0 or LINE
			t.box.BackgroundColor3 = on and C.accent or C.field
			t.boxEdge.Enabled, t.mark.Visible = not on, on
			if name == "" then
				t.note.Text = "Best for your quests"
			else
				local _, helps = scoreField(t.zone, S.quests)
				local why = skipped(name)
				t.note.Text = why and why:sub(1, 1):upper() .. why:sub(2) or helps > 0 and "Helps " .. helps .. (helps == 1 and " task" or " tasks") or "No quest needs it"
				t.note.TextColor3 = why and C.attention or helps > 0 and C.soft or C.faint
			end
		end
	end
	local function addField(name, label, zone, order)
		local b = round(make("TextButton", grid, { Text = "", LayoutOrder = order }), 12)
		hoverable(b, function() return cfg.field == name and PICKED or 1 end)
		local tick = box(b, C.field, 6, { Size = UDim2.fromOffset(20, 20), Position = UDim2.new(0, 12, 0.5, -10) })
		tiles[name] = {
			button = b, zone = zone, edge = outline(b), box = tick, boxEdge = outline(tick, C.edge, 0, 1.5),
			mark = box(tick, C.onAccent, 4, { Size = UDim2.fromOffset(8, 8), Position = UDim2.fromOffset(6, 6) }),
			note = make("TextLabel", b, { TextSize = 13, TextColor3 = C.soft, Position = UDim2.fromOffset(43, 30), Size = UDim2.new(1, -49, 0, 16) }),
		}
		make("TextLabel", b, { Text = label, FontFace = SEMI, Position = UDim2.fromOffset(43, 11), Size = UDim2.new(1, -49, 0, 18) })
		b.MouseButton1Click:Connect(function()
			if name ~= "" then S.skips[name] = nil end
			cfg.field, S.replan = name, true
			save()
			refreshFields()
		end)
	end
	addField("", "Automatic", nil, 0)
	for i, z in fields() do addField(z.Name, z.Name, z, i) end

	-- Rows used by the Auto and Settings pages
	local settingRefresh = {}
	local function setting(parent, order, label, note)
		local b = round(make("TextButton", parent, { Text = "", Size = UDim2.new(1, 0, 0, 58), LayoutOrder = order }), 12)
		hoverable(b)
		if order > 1 then rule(b) end
		make("TextLabel", b, { Text = label, FontFace = MEDIUM, Position = UDim2.fromOffset(12, 11), Size = UDim2.new(1, -120, 0, 18) })
		local hint = make("TextLabel", b, { Text = note, TextSize = 14, TextColor3 = C.soft, Position = UDim2.fromOffset(12, 30), Size = UDim2.new(1, -120, 0, 17) })
		return b, hint
	end
	local function toggle(parent, order, key, label, note)
		local b = setting(parent, order, label, note)
		local set = switch(b)
		local function refresh() set(cfg[key]) end
		table.insert(settingRefresh, refresh)
		b.MouseButton1Click:Connect(function()
			cfg[key] = not cfg[key]
			if BEHAVIOUR[key] ~= nil then S.replan = true end
			save()
			refresh()
		end)
	end
	local function choice(parent, order, label, note, text, click)
		local b = setting(parent, order, label, note)
		local tag = box(b, C.raised, 15, { Size = UDim2.fromOffset(92, 30), AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0) })
		local value = make("TextLabel", tag, { FontFace = MEDIUM, TextSize = 14, Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center })
		local function refresh() value.Text = text() end
		table.insert(settingRefresh, refresh)
		b.MouseButton1Click:Connect(function() click() save() refresh() end)
	end

	-- Auto page: every switch, all off to begin with
	section(pages.Auto, 1, "Quests and fields")
	local questSet = card(pages.Auto, 2)
	toggle(questSet, 1, "farm", "Collect pollen", "Walks to the field your quests need.")
	toggle(questSet, 2, "tokens", "Grab tokens", "Picks up tokens while in a field.")
	toggle(questSet, 3, "turnIn", "Turn in quests", "Walks to the bear when one is done.")
	toggle(questSet, 4, "acceptNew", "Take the next quest", "Talks to the bear again after turning in.")
	toggle(questSet, 5, "dispensers", "Free pickups", "Dispensers and clocks that cost nothing.")
	choice(questSet, 6, "Quest order", "Help the most at once, or finish one", function() return cfg.mode == "most" and "Most" or "One by one" end,
		function() cfg.mode = cfg.mode == "most" and "one" or "most" S.replan = true end)
	choice(questSet, 7, "Go home at", "How full the bag gets first.", function() return cfg.bag .. "%" end,
		function() cfg.bag = cfg.bag <= 50 and 100 or cfg.bag - 25 end)

	section(pages.Auto, 3, "Auto kill")
	local mobSet, mobRows = card(pages.Auto, 4), {}
	local function clock(s) return ("%d:%02d"):format(s // 60, s % 60) end
	local function mobState(kind)
		local ready, soonest, why, weak = 0, nil, nil, nil
		for _, sp in workspace.MonsterSpawners:GetChildren() do
			local k = sp:FindFirstChild("MonsterType")
			if k and k.Value == kind then
				local left = respawnIn(sp)
				local reason = skipped("mob " .. sp.Name)
				local ours, theirs = matchUp(groupOf(sp))
				if ours < theirs then
					if not weak or theirs - ours < weak[2] - weak[1] then weak = { ours, theirs } end
				elseif reason then why = reason
				elseif left <= 0 then ready += 1
				elseif not soonest or left < soonest then soonest = left end
			end
		end
		return ready > 0 and ready .. " ready" or soonest and "back in " .. clock(math.ceil(soonest)) or why or weak and ("too strong, you %d vs %d"):format(weak[1], weak[2]) or "none here"
	end
	for i, m in ipairs(MOBS) do
		local kind = m[1]
		local b, note = setting(mobSet, i, m[2], m[3])
		mobRows[kind] = { set = switch(b), note = note, about = m[3] }
		b.MouseButton1Click:Connect(function()
			cfg.mobs[kind] = not cfg.mobs[kind] and true or nil
			for _, sp in workspace.MonsterSpawners:GetChildren() do S.skips["mob " .. sp.Name] = nil end
			S.replan = true
			save()
			refreshAuto()
		end)
	end
	choice(mobSet, #MOBS + 1, "Run away at", "Health left when it goes to rest.", function() return cfg.retreat .. "%" end,
		function() cfg.retreat = cfg.retreat >= 70 and 30 or cfg.retreat + 10 end)

	section(pages.Auto, 5, "Use items")
	local itemSet, itemRows = card(pages.Auto, 6), {}
	choice(itemSet, 1, "Use each one every", "Longer if the item has its own cooldown.", function() return cfg.itemEvery < 60 and cfg.itemEvery .. " sec" or cfg.itemEvery // 60 .. " min" end,
		function() cfg.itemEvery = ({ [30] = 60, [60] = 120, [120] = 300, [300] = 600 })[cfg.itemEvery] or 30 end)
	choice(itemSet, 2, "Always keep", "Never uses the last few of anything.", function() return tostring(cfg.itemKeep) end,
		function() cfg.itemKeep = ({ [0] = 1, [1] = 5, [5] = 10, [10] = 25 })[cfg.itemKeep] or 0 end)
	toggle(itemSet, 3, "questItems", "Use items for quests", "When a quest asks, uses just enough.")
	local function addItem(name, order, when)
		local def = EggTypes.Get(name)
		if not def then return end
		local b, note = setting(itemSet, order, def.DisplayName or name, "")
		itemRows[name] = { button = b, set = switch(b), note = note, when = when }
		b.MouseButton1Click:Connect(function()
			cfg.items[name] = not cfg.items[name] and true or nil
			save()
			refreshAuto()
		end)
	end
	for i, name in ipairs(FIELD_ITEMS) do addItem(name, 10 + i, "used in fields") end
	for i, name in ipairs(BAG_ITEMS) do addItem(name, 50 + i, "used when the bag is full") end
	toggle(itemSet, 90, "feed", "Feed treats", "Gives plain treats to your weakest bee.")

	function refreshAuto()
		for kind, row in pairs(mobRows) do
			row.set(cfg.mobs[kind] == true)
			row.note.Text = mobState(kind) .. ". " .. row.about
		end
		for name, row in pairs(itemRows) do
			local n = itemCount(name)
			row.button.Visible = n > 0 or cfg.items[name] == true -- only what you own
			row.note.Text = n .. " left, " .. row.when
			row.set(cfg.items[name] == true)
		end
	end
	table.insert(settingRefresh, function() refreshAuto() end)

	section(pages.Auto, 7, "Shopping and eggs")
	local shopSet = card(pages.Auto, 8)
	toggle(shopSet, 1, "buyGear", "Buy better gear", "Bags and tools that cost only honey.")
	toggle(shopSet, 2, "buyEggs", "Buy eggs", "Basic eggs while the hive has room.")
	toggle(shopSet, 3, "hatch", "Hatch basic eggs", "Puts them in empty slots.")
	toggle(shopSet, 4, "hatchSpecial", "Hatch special eggs", "Silver, gold and diamond, in empty slots.")

	-- Configurations: named copies of everything in Auto plus the field choice
	local CONFIG_FILE = "autoquest_configs.json"
	local configs = {}
	pcall(function()
		if isfile(CONFIG_FILE) then configs = Http:JSONDecode(readfile(CONFIG_FILE)) end
	end)
	S.configs = configs
	local function saveConfigs() pcall(function() writefile(CONFIG_FILE, Http:JSONEncode(configs)) end) end
	local applyLook
	local function useConfig(values, name)
		for k, default in pairs(BEHAVIOUR) do
			local v = values[k]
			cfg[k] = copy(type(v) == type(default) and v or default)
		end
		cfg.showPath = values.showPath == true
		cfg.config, S.replan = name, true
		save()
		applyLook()
	end

	section(pages.Settings, 1, "Configurations")
	local configSet, configRows = card(pages.Settings, 2), {}
	local newRow = make("Frame", configSet, { Size = UDim2.new(1, 0, 0, 54), LayoutOrder = 1 })
	local nameBox = round(make("TextBox", newRow, {
		Text = "", PlaceholderText = "Name this setup", PlaceholderColor3 = C.faint, FontFace = BODY, TextSize = 15, TextColor3 = C.ink,
		TextXAlignment = Enum.TextXAlignment.Left, ClearTextOnFocus = false, BackgroundColor3 = C.field, ClipsDescendants = true,
		Position = UDim2.fromOffset(12, 10), Size = UDim2.new(1, -112, 0, 34),
	}), 10)
	outline(nameBox)
	make("UIPadding", nameBox, { PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 12) })
	local saveBtn = round(make("TextButton", newRow, {
		Text = "Save", FontFace = SEMI, BackgroundColor3 = C.raised, BackgroundTransparency = 0,
		Position = UDim2.new(1, -92, 0, 10), Size = UDim2.fromOffset(80, 34),
	}), 17)
	local function refreshConfigs()
		for _, row in pairs(configRows) do row:Destroy() end
		table.clear(configRows)
		local names = {}
		for name in pairs(configs) do table.insert(names, name) end
		table.sort(names)
		for i, name in ipairs(names) do
			local b = setting(configSet, i + 1, name, cfg.config == name and "Loaded last" or "Click to load")
			local del = round(make("TextButton", b, {
				Text = "Delete", FontFace = MEDIUM, TextSize = 14, BackgroundColor3 = C.raised, BackgroundTransparency = 0,
				AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(92, 30),
			}), 15)
			b.MouseButton1Click:Connect(function() useConfig(configs[name], name) end)
			del.MouseButton1Click:Connect(function()
				if del.Text == "Delete" then
					del.Text = "Sure?"
					task.delay(3, function() if del.Parent then del.Text = "Delete" end end)
					return
				end
				configs[name] = nil
				if cfg.config == name then cfg.config = "" end
				save()
				saveConfigs()
				refreshConfigs()
			end)
			configRows[name] = b
		end
	end
	table.insert(settingRefresh, refreshConfigs)
	local function saveConfig()
		local name = nameBox.Text:gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 24)
		if name == "" then name = cfg.config end -- empty box: update the one in use
		if name == "" then nameBox.PlaceholderText = "Type a name first" return end
		local values = { showPath = cfg.showPath }
		for k in pairs(BEHAVIOUR) do values[k] = copy(cfg[k]) end
		configs[name], cfg.config, nameBox.Text = values, name, ""
		save()
		saveConfigs()
		refreshConfigs()
	end
	saveBtn.MouseButton1Click:Connect(saveConfig)
	choice(configSet, 100, "Everything off", "Turns off every switch in Auto.", function() return "Turn off" end, function() useConfig({}, "") end)

	section(pages.Settings, 7, "Other")
	local otherSet = card(pages.Settings, 8)
	toggle(otherSet, 1, "showPath", "Show path", "Draws a line along the route.")
	choice(otherSet, 2, "Try skipped things again", "Clears stuck fields, quests and mobs.", function() return "Reset" end, function() table.clear(S.skips) end)
	-- Look
	local function place()
		local s, area = winScale.Scale, gui.AbsoluteSize
		local x, y = tonumber(cfg.pos.x) or 14, tonumber(cfg.pos.y) or -14
		-- Keep the title bar reachable whatever the size of the game window
		x = math.clamp(x, 0, math.max(0, area.X - 120))
		y = math.clamp(y, H * s - area.Y, H * s - 60)
		win.Position = UDim2.new(0, x, 1, y)
	end
	function applyLook()
		C.accent = Color3.fromHex(cfg.accent)
		winScale.Scale, pillScale.Scale = scale * cfg.size / 100, scale * cfg.size / 100
		for _, g in ipairs(glass) do g.BackgroundTransparency = cfg.glass / 100 end
		runBtn.BackgroundColor3 = C.accent
		for _, seg in ipairs(segments) do seg.Color = Color3.fromHex(cfg.lineColor) end
		for _, f in ipairs(settingRefresh) do f() end
		refreshQuests()
		refreshFields()
		showTab(current)
		place()
	end

	local SWATCHES = { "F5F5F5", "7AB0FF", "5EE0C1", "4ADE80", "C8F04B", "F5B731", "FB9A5B", "FF8FB3", "B69CFF" }
	local function colors(parent, order, key, label)
		local row = make("Frame", parent, { Size = UDim2.new(1, 0, 0, 78), LayoutOrder = order })
		if order > 1 then rule(row) end
		make("TextLabel", row, { Text = label, FontFace = MEDIUM, Position = UDim2.fromOffset(12, 10), Size = UDim2.new(1, -24, 0, 18) })
		local rings = {}
		for i, hex in ipairs(SWATCHES) do
			local b = round(make("TextButton", row, {
				Text = "", Size = UDim2.fromOffset(26, 26), Position = UDim2.fromOffset(14 + (i - 1) * 38, 38),
				BackgroundColor3 = Color3.fromHex(hex), BackgroundTransparency = 0,
			}), 13)
			-- Picked colour: a dark gap and a ring around the dot
			rings[hex] = round(make("Frame", row, { Size = UDim2.fromOffset(32, 32), Position = UDim2.fromOffset(11 + (i - 1) * 38, 35) }), 16)
			outline(rings[hex], C.ink, 0, 2)
			b.MouseButton1Click:Connect(function() cfg[key] = hex save() applyLook() end)
		end
		table.insert(settingRefresh, function() for hex, ring in pairs(rings) do ring.Visible = cfg[key] == hex end end)
	end
	local function cycleThrough(key, list)
		local at = table.find(list, cfg[key]) or 0
		cfg[key] = list[at % #list + 1]
		applyLook()
	end

	section(pages.Settings, 9, "Customize")
	local lookSet = card(pages.Settings, 10)
	colors(lookSet, 1, "accent", "Menu color")
	colors(lookSet, 2, "lineColor", "Path color")
	choice(lookSet, 3, "Path width", "How thick the line on the ground is.", function() return ({ [20] = "Thin", [45] = "Normal", [90] = "Thick" })[cfg.lineWidth] or "Custom" end,
		function() cycleThrough("lineWidth", { 20, 45, 90 }) end)
	choice(lookSet, 4, "Menu size", "Makes the whole window bigger or smaller.", function() return cfg.size .. "%" end,
		function() cycleThrough("size", { 70, 80, 90, 100, 110, 120 }) end)
	choice(lookSet, 5, "See-through", "Lets the game show behind the menu.", function() return cfg.glass == 0 and "Off" or cfg.glass .. "%" end,
		function() cycleThrough("glass", { 0, 15, 30, 45, 60 }) end)
	choice(lookSet, 6, "Default look", "Puts colors, size and position back.", function() return "Reset" end, function()
		cfg.accent, cfg.lineColor, cfg.lineWidth, cfg.size, cfg.glass, cfg.pos = "F5F5F5", "F5B731", 45, 100, 0, {}
		applyLook()
	end)

	-- Keybinds
	local ACTIONS = {
		toggle = function() if S.running then stop() else start() end end,
		menu = function() setShown(not win.Visible) end,
		home = function() S.goHome, S.replan = true, true end,
		skip = function()
			local name = S.plan.field
			if not name or not S.running then return end
			if cfg.field == name then cfg.field = "" save() end
			skip(name, "skipped by you", 600)
			S.replan = true
		end,
		path = function() cfg.showPath = not cfg.showPath save() for _, f in ipairs(settingRefresh) do f() end end,
	}
	S.actions = ACTIONS
	-- Keys the game itself needs
	local TAKEN = { W = true, A = true, S = true, D = true, E = true, Space = true, Up = true, Down = true, Left = true, Right = true, Slash = true }
	local binding, boundAt = nil, 0
	local function keyName(k) return k == "" and "Not set" or (k:gsub("(%l)(%u)", "%1 %2")) end
	section(pages.Settings, 11, "Keybinds")
	local keySet = card(pages.Settings, 12)
	local function keybind(order, id, label, note)
		local b = setting(keySet, order, label, note)
		local tag = box(b, C.raised, 15, { Size = UDim2.fromOffset(104, 30), AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0) })
		local value = make("TextLabel", tag, { FontFace = MEDIUM, TextSize = 14, Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center })
		table.insert(settingRefresh, function()
			local on = binding == id
			value.Text = on and "Press a key" or keyName(cfg.keys[id])
			value.TextColor3 = on and C.onAccent or cfg.keys[id] == "" and C.faint or C.ink
			tag.BackgroundColor3 = on and C.accent or C.raised
		end)
		b.MouseButton1Click:Connect(function()
			binding = binding ~= id and id or nil
			for _, f in ipairs(settingRefresh) do f() end
		end)
	end
	keybind(1, "toggle", "Start or stop", "Same as the button at the top.")
	keybind(2, "menu", "Show or hide menu", "Shrinks it to a small pill.")
	keybind(3, "home", "Make honey now", "Goes to the hive before the bag is full.")
	keybind(4, "skip", "Skip this field", "Leaves it alone for 10 minutes.")
	keybind(5, "path", "Show or hide path", "Turns the line on and off.")
	local bindHelp = make("TextLabel", pages.Settings, { TextSize = 14, TextColor3 = C.faint, Size = UDim2.new(1, -12, 0, 20), LayoutOrder = 13 })
	local HELP = "Click one, then press a key. Backspace clears it, Escape cancels."
	table.insert(settingRefresh, function()
		bindHelp.Text = HELP
		keyHint.Text = keyName(cfg.keys.toggle) .. " starts and stops. " .. keyName(cfg.keys.menu) .. " hides this window."
	end)

	local function finishBinding(key)
		local id = binding
		if key ~= "Escape" then
			if TAKEN[key] then bindHelp.Text = keyName(key) .. " is used by the game, pick another." return end
			if key == "Backspace" then key = "" end
			for other, k in pairs(cfg.keys) do if key ~= "" and k == key and other ~= id then cfg.keys[other] = "" end end
			cfg.keys[id] = key
			save()
		end
		binding, boundAt = nil, os.clock()
		for _, f in ipairs(settingRefresh) do f() end
	end

	-- Dragging
	local conns = {}
	do
		local from, origin
		head.InputBegan:Connect(function(i)
			if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
				from, origin = i.Position, win.Position
			end
		end)
		table.insert(conns, UIS.InputChanged:Connect(function(i)
			if from and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
				local d = i.Position - from
				win.Position = UDim2.new(origin.X.Scale, origin.X.Offset + d.X, origin.Y.Scale, origin.Y.Offset + d.Y)
			end
		end))
		table.insert(conns, UIS.InputEnded:Connect(function(i)
			if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
				if from then
					from = nil
					cfg.pos = { x = win.Position.X.Offset, y = win.Position.Y.Offset }
					save()
					place()
				end
			end
		end))
	end
	table.insert(conns, UIS.InputBegan:Connect(function(input, typing)
		if input.UserInputType ~= Enum.UserInputType.Keyboard then return end
		local key = input.KeyCode.Name
		if binding then
			if not UIS:GetFocusedTextBox() then finishBinding(key) end
			return
		end
		if typing or os.clock() - boundAt < 0.2 then return end
		for id, k in pairs(cfg.keys) do
			if k == key and ACTIONS[id] then ACTIONS[id]() return end
		end
	end))

	local function short(n)
		for _, u in ipairs({ { 1e12, "T" }, { 1e9, "B" }, { 1e6, "M" }, { 1e3, "K" } }) do
			if n >= u[1] then return ("%.1f%s"):format(n / u[1], u[2]) end
		end
		return tostring(math.floor(n))
	end

	-- Always on while the script is loaded: Roblox fires Idled after a couple of quiet minutes and kicks at 20.
	-- A right click counts as being here. It needs more rights than the game modules allow, so raise them just for that.
	table.insert(conns, lp.Idled:Connect(function()
		if setthreadidentity then setthreadidentity(8) end
		local ok, err = pcall(function()
			local user = game:GetService("VirtualUser")
			user:CaptureController()
			user:ClickButton2(Vector2.zero)
		end)
		if setthreadidentity then setthreadidentity(2) end
		if ok then S.afk = (S.afk or 0) + 1 else S.uiError = "anti-AFK: " .. tostring(err) end
	end))

	local lastHoney = lp.CoreStats.Honey.Value
	table.insert(conns, lp.CoreStats.Honey.Changed:Connect(function(v)
		if S.running and v > lastHoney then S.honey += v - lastHoney end
		lastHoney = v
	end))

	local function refreshStatus()
		local ready = 0
		for _, q in ipairs(S.quests) do if q.done then ready += 1 end end
		local dot = S.running and C.good or C.edge
		nowDot.BackgroundColor3, countDot.BackgroundColor3, pillDot.BackgroundColor3 = dot, dot, dot
		countText.Text = tostring(#S.quests)
		runBtn.Text = S.running and "Stop" or "Start"
		pageHint.Text = current == "Status" and (S.running and "Running" or "Stopped")
			or current == "Auto" and (anythingOn() and "Pick what it does for you" or "Everything is off")
			or current == "Quests" and #S.quests .. " active, " .. ready .. " done"
			or current == "Fields" and "Pick one, or leave it automatic" or "Saved on this PC"

		statusText.Text = S.status:sub(1, 1):upper() .. S.status:sub(2)
		planText.Text = S.plan.only and "Finishing " .. S.plan.only
			or S.plan.field and S.plan.field .. " helps " .. S.plan.helps .. (S.plan.helps == 1 and " task" or " tasks") or "Choosing what to do"
		statRows.Bag.Text = short(pollen()) .. " / " .. short(capacity())
		statRows["Honey made"].Text = short(S.honey)
		statRows["Honey per hour"].Text = S.active > 60 and short(S.honey / S.active * 3600) or "measuring"
		statRows["Saving for"].Text = S.want and S.want.label .. ", " .. short(S.want.price) or "nothing"
		statRows.Bought.Text = #S.bought > 0 and #S.bought .. " (" .. S.bought[#S.bought] .. ")" or "0"
		statRows["Eggs hatched"].Text = tostring(S.hatched)
		statRows["Quests turned in"].Text = tostring(#S.turnedIn)
		S.kills = killTotal() - killsBefore
		statRows["Mobs beaten"].Text = tostring(S.kills)
		statRows["Items used"].Text = tostring(S.used)
		statRows["Free pickups"].Text = tostring(#S.dispensed)
		statRows.Trips.Text = tostring(S.trips)
		statRows["Running for"].Text = ("%d:%02d:%02d"):format(S.active // 3600, S.active % 3600 // 60, S.active % 60)
	end

	applyLook()

	task.spawn(function()
		local n = 0
		while S.alive and gui.Parent do
			local dt = task.wait(0.5)
			if S.running then S.active += dt end
			local ok, err = pcall(function()
				if n % 4 == 0 then S.quests = readQuests() end
				refreshStatus()
				if current == "Quests" then refreshQuests() elseif current == "Fields" then refreshFields() elseif current == "Auto" then refreshAuto() end
			end)
			if not ok then S.uiError = tostring(err) end
			n += 1
		end
		S.running = false
		line:Destroy()
		for _, c in ipairs(conns) do c:Disconnect() end
	end)
end

buildMenu()
start()
