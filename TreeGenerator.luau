-- Connected Discord-GitHub
-- Discord: alphahama - GitHub:
local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local TreeBaseplate: BasePart = workspace:WaitForChild("TreeBaseplate") :: BasePart

-- Defines the expected structure for any species configuration loaded from TreeConfigs
export type TreeConfig = {
	AvgTrunkThickness: number,
	AvgHeight: number,
	AvgGrowthTime: number,
	Hardness: number,
	MaxBranches: number,
	MaxDepth: number,
	MaxBranchesPerBranch: number,
	ValuePerUnitLog: number,
	ValuePerUnitPlank: number,
	RespawnTime: number,
	Color: Color3,
	Material: Enum.Material,
	LeafAvgHeight: number,
	LeafAvgThickness: number,
	LeafColor: Color3,
	LeafMaterial: Enum.Material,
}

type TreeGeneratorImpl = {
	__index: TreeGeneratorImpl,
	new: (baseplate: BasePart, treeId: string) -> TreeGenerator?,
	RegisterSpecies: (treeId: string, config: TreeConfig) -> (),
	InitializeTreePart: (self: TreeGenerator, part: BasePart, depth: number) -> (),
	CreateTrunk: (self: TreeGenerator) -> BasePart,
	CreateBranch: (self: TreeGenerator, parent: BasePart, index: number, totalBranches: number) -> BasePart,
	CreateLeaf: (self: TreeGenerator, parent: BasePart) -> BasePart,
	GrowRecursively: (self: TreeGenerator, parent: BasePart, currentDepth: number, stepDelay: number?) -> (),
	Generate: (self: TreeGenerator, stepDelay: number?) -> BasePart?,
	PruneBranch: (self: TreeGenerator, branchPart: BasePart) -> number,
	GetTotalWoodVolume: (self: TreeGenerator) -> number,
	GetCanopyBounds: (self: TreeGenerator) -> (CFrame, Vector3),
	Destroy: (self: TreeGenerator) -> (),
}

export type TreeGenerator = typeof(setmetatable(
	{} :: {
		Baseplate: BasePart,
		TreeId: string,
		Config: TreeConfig,
		Trunk: BasePart?,
		WoodParts: { BasePart },
		LeafParts: { BasePart },
	},
	{} :: TreeGeneratorImpl
	))

-- Loads external TreeConfigs ModuleScript if available, otherwise initializes with a built-in Oak fallback
local LoadedConfigs: { [string]: TreeConfig } = {}
local configModule = ReplicatedStorage:FindFirstChild("TreeConfigs")

if configModule and configModule:IsA("ModuleScript") then
	LoadedConfigs = require(configModule) :: { [string]: TreeConfig }
else
	LoadedConfigs = {
		Oak = {
			AvgTrunkThickness = 1.1,
			AvgHeight = 8.5,
			AvgGrowthTime = 180,
			Hardness = 10,
			MaxBranches = 3,
			MaxDepth = 3,
			MaxBranchesPerBranch = 2,
			ValuePerUnitLog = 1.2,
			ValuePerUnitPlank = 10,
			RespawnTime = 180,
			Color = Color3.fromRGB(96, 48, 16),
			Material = Enum.Material.Concrete,
			LeafAvgHeight = 0.7,
			LeafAvgThickness = 4.5,
			LeafColor = Color3.fromRGB(25, 100, 22),
			LeafMaterial = Enum.Material.Grass,
		},
	}
end

-- Converts decimal variance ratios into integer bounds for math.random
local function getRandomRange(baseValue: number, varianceRatio: number): number
	local delta = baseValue * varianceRatio
	local minScaled = math.floor((baseValue - delta) * 100)
	local maxScaled = math.ceil((baseValue + delta) * 100)
	return math.random(minScaled, maxScaled) / 100
end

local TreeGenerator = {} :: TreeGeneratorImpl
TreeGenerator.__index = TreeGenerator

-- Allows external scripts to register new tree species into the active config table at runtime
function TreeGenerator.RegisterSpecies(treeId: string, config: TreeConfig)
	LoadedConfigs[treeId] = config
end

-- Constructs a generator object bound to a specific baseplate and species ID
function TreeGenerator.new(baseplate: BasePart, treeId: string): TreeGenerator?
	local selectedConfig = LoadedConfigs[treeId]
	if not selectedConfig then
		warn("Invalid TreeID provided:", treeId)
		return nil
	end

	local self = setmetatable({
		Baseplate = baseplate,
		TreeId = treeId,
		Config = selectedConfig,
		Trunk = nil,
		WoodParts = {},
		LeafParts = {},
	}, TreeGenerator)

	return self
end

-- Tags wood segments via CollectionService and stores Hardness and Depth attributes for axe interactions
function TreeGenerator:InitializeTreePart(part: BasePart, depth: number)
	CollectionService:AddTag(part, "Cuttable")
	part:SetAttribute("Hardness", part.Size.X * self.Config.Hardness)
	part:SetAttribute("BranchDepth", depth)
	table.insert(self.WoodParts, part)
end

-- Creates the anchored root trunk and positions it flush on top of the baseplate using relative CFrame offsetting
function TreeGenerator:CreateTrunk(): BasePart
	local height = getRandomRange(self.Config.AvgHeight, 0.20)
	local thickness = getRandomRange(self.Config.AvgTrunkThickness, 0.15)

	local trunk = Instance.new("Part")
	trunk.Name = "Trunk"
	trunk.Anchored = true
	trunk.Size = Vector3.new(thickness, height, thickness)
	trunk.CFrame = self.Baseplate.CFrame * CFrame.new(0, (self.Baseplate.Size.Y / 2) + (height / 2), 0)
	trunk.Material = self.Config.Material
	trunk.Color = self.Config.Color
	trunk.Parent = self.Baseplate

	self:InitializeTreePart(trunk, 0)
	self.Trunk = trunk

	return trunk
end

-- Orients anchored child branches around the parent's top face by chaining local-space CFrame rotations
function TreeGenerator:CreateBranch(parent: BasePart, index: number, totalBranches: number): BasePart
	local branchThickness = math.random(math.floor(parent.Size.X * 60), math.floor(parent.Size.X * 90)) / 100
	local branchHeight = branchThickness * math.random(5, 8)

	local branch = Instance.new("Part")
	branch.Name = "Branch"
	branch.Anchored = true
	branch.Size = Vector3.new(branchThickness, branchHeight, branchThickness)
	branch.Material = self.Config.Material
	branch.Color = self.Config.Color

	-- Splits 2*pi radians into equal radial slices so sibling branches spread evenly around the parent
	local inclination = math.rad(math.random(20, 50))
	local sliceSize = (math.pi * 2) / totalBranches
	local baseAngle = (index - 1) * sliceSize

	local yawAngle: number
	if totalBranches <= 2 then
		yawAngle = baseAngle + math.rad(math.random(-90, 90))
	else
		yawAngle = baseAngle + math.rad(math.random(-30, 30))
	end

	-- Moves pivot to parent's top center, rotates yaw and pitch locally, then shifts along the new up-vector
	branch.CFrame = (parent.CFrame * CFrame.new(0, parent.Size.Y / 2, 0))
		* CFrame.Angles(0, yawAngle, 0)
		* CFrame.Angles(inclination, 0, 0)
		* CFrame.new(0, branch.Size.Y / 2, 0)

	branch.Parent = parent

	return branch
end

-- Spawns anchored, non-collidable leaf clusters aligned to the tip of terminal branches
function TreeGenerator:CreateLeaf(parent: BasePart): BasePart
	local leafHeight = getRandomRange(self.Config.LeafAvgHeight, 0.25)
	local leafSizeX = getRandomRange(self.Config.LeafAvgThickness, 0.40)
	local leafSizeZ = getRandomRange(self.Config.LeafAvgThickness, 0.40)

	local leaf = Instance.new("Part")
	leaf.Name = "Leaf"
	leaf.Anchored = true
	leaf.CanCollide = false
	leaf.Material = self.Config.LeafMaterial
	leaf.Color = self.Config.LeafColor
	leaf.Size = Vector3.new(leafSizeX, leafHeight, leafSizeZ)
	leaf.CFrame = parent.CFrame * CFrame.new(0, (parent.Size.Y / 2) + (leaf.Size.Y / 2), 0)
	leaf.Parent = parent

	table.insert(self.LeafParts, leaf)

	return leaf
end

-- Recursively builds anchored child branches until hitting MaxDepth or rolling zero children
function TreeGenerator:GrowRecursively(parent: BasePart, currentDepth: number, stepDelay: number?)
	if stepDelay and stepDelay > 0 then
		task.wait(stepDelay)
	end

	if currentDepth >= self.Config.MaxDepth then
		self:CreateLeaf(parent)
		return
	end

	local numChildren = math.random(0, self.Config.MaxBranchesPerBranch)
	if numChildren == 0 then
		self:CreateLeaf(parent)
		return
	end

	for i = 1, numChildren do
		local newBranch = self:CreateBranch(parent, i, numChildren)
		self:InitializeTreePart(newBranch, currentDepth)
		self:GrowRecursively(newBranch, currentDepth + 1, stepDelay)
	end
end

-- Generates the anchored trunk and kicks off recursive branching (with optional growth delay per depth)
function TreeGenerator:Generate(stepDelay: number?): BasePart?
	if self.Trunk then
		self:Destroy()
	end

	local trunk = self:CreateTrunk()
	local primaryCount = math.random(1, self.Config.MaxBranches)

	for i = 1, primaryCount do
		local firstBranch = self:CreateBranch(trunk, i, primaryCount)
		self:InitializeTreePart(firstBranch, 1)
		self:GrowRecursively(firstBranch, 2, stepDelay)
	end

	return trunk
end

-- Removes a specific anchored branch and its descendants while purging stale references from tracking tables
function TreeGenerator:PruneBranch(branchPart: BasePart): number
	local removedVolume = branchPart.Size.X * branchPart.Size.Y * branchPart.Size.Z
	for _, descendant in ipairs(branchPart:GetDescendants()) do
		if descendant:IsA("BasePart") and descendant.Name == "Branch" then
			removedVolume += (descendant.Size.X * descendant.Size.Y * descendant.Size.Z)
		end
	end

	branchPart:Destroy()

	for i = #self.WoodParts, 1, -1 do
		if not self.WoodParts[i]:IsDescendantOf(game) then
			table.remove(self.WoodParts, i)
		end
	end

	for i = #self.LeafParts, 1, -1 do
		if not self.LeafParts[i]:IsDescendantOf(game) then
			table.remove(self.LeafParts, i)
		end
	end

	return removedVolume
end

-- Calculates total wood volume in cubic studs across all remaining anchored segments
function TreeGenerator:GetTotalWoodVolume(): number
	local totalVolume = 0
	for _, part in ipairs(self.WoodParts) do
		totalVolume += (part.Size.X * part.Size.Y * part.Size.Z)
	end
	return totalVolume
end

-- Computes an axis-aligned bounding CFrame and Size enclosing every generated wood and leaf part
function TreeGenerator:GetCanopyBounds(): (CFrame, Vector3)
	if not self.Trunk then
		return self.Baseplate.CFrame, Vector3.zero
	end

	local minVec = self.Trunk.Position - (self.Trunk.Size / 2)
	local maxVec = self.Trunk.Position + (self.Trunk.Size / 2)

	for _, part in ipairs(self.LeafParts) do
		local halfSize = part.Size / 2
		minVec = minVec:Min(part.Position - halfSize)
		maxVec = maxVec:Max(part.Position + halfSize)
	end

	local boundsSize = maxVec - minVec
	local centerCFrame = CFrame.new((minVec + maxVec) / 2)
	return centerCFrame, boundsSize
end

-- Cleans up the root trunk instance (cascading to child branches/leaves) and resets tracking arrays
function TreeGenerator:Destroy()
	if self.Trunk then
		self.Trunk:Destroy()
		self.Trunk = nil
	end

	table.clear(self.WoodParts)
	table.clear(self.LeafParts)
end

-- Demo loop: cycles through every species in LoadedConfigs, grows the tree progressively, then resets
local AvailableSpecies: { string } = {}
for speciesName in pairs(LoadedConfigs) do
	table.insert(AvailableSpecies, speciesName)
end

local CurrentIndex = 1
while #AvailableSpecies > 0 do
	local speciesId = AvailableSpecies[CurrentIndex]
	local tree = TreeGenerator.new(TreeBaseplate, speciesId)

	if tree then
		tree:Generate(0.15)
		task.wait(3)
		tree:Destroy()
	end

	CurrentIndex = (CurrentIndex % #AvailableSpecies) + 1
	task.wait(0.5)
end