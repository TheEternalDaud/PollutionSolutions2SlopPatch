require "util"
require "constants"

-- Configuration
local POLLUTION_COLLECTOR_NAME = "pollutioncollector"
local TOXIC_DUMP_NAME = "dump-site"
local session_initialized = false

function PrintToAll(message)
    if message[1] == "autodeconstruct-debug" then
        table.insert(message, 2, debug.getinfo(2).name)
    end
    for _,p in pairs(game.players) do
        p.print(message)
    end
end

--==============--
-- Namespace & Initialization --
--==============--
PollutionSolutions2 = {}

function PollutionSolutions2.InitGlobals()
    storage.toxicDumps = storage.toxicDumps or {}
    storage.collectors = storage.collectors or {}
    storage.spilledLoot = storage.spilledLoot or {}
    storage.lootToCheck = storage.lootToCheck or {}

    for _, surface in pairs(game.surfaces) do
        for _, entity in pairs(surface.find_entities_filtered{name=TOXIC_DUMP_NAME}) do
            AddToxicDump(entity)
        end
        for _, entity in pairs(surface.find_entities_filtered{name=POLLUTION_COLLECTOR_NAME}) do
            AddPollutionCollector(entity)
        end
        -- Safe item searching for Factorio 2.0 to prevent "Unknown Entity" crashes
        local items = surface.find_entities_filtered{type="item-on-ground"}
        for _, entity in pairs(items) do
            if entity.valid and entity.stack and (entity.stack.name == "red-xenomass" or entity.stack.name == "blue-xenomass") then
                storage.spilledLoot[entity] = game.forces.neutral
            end
        end
    end
end

function ForceRefreshAllCollectors()
    local count = 0
    for _, surface in pairs(game.surfaces) do
        local collectors = surface.find_entities_filtered{name=POLLUTION_COLLECTOR_NAME}
        for _, old_collector in pairs(collectors) do
            if old_collector and old_collector.valid then
                local old_fluid = old_collector.fluidbox[1]
                local pos = old_collector.position
                local force = old_collector.force
                local dir = old_collector.direction
                
                if storage.collectors then storage.collectors[old_collector.unit_number] = nil end
                old_collector.destroy()
                
                local new_collector = surface.create_entity({
                    name = POLLUTION_COLLECTOR_NAME,
                    position = pos,
                    force = force,
                    direction = dir
                })
                
                if new_collector and new_collector.valid then
                    if old_fluid then new_collector.fluidbox[1] = old_fluid end
                    AddPollutionCollector(new_collector)
                    count = count + 1
                end
            end
        end
    end
end

function SessionInit()
    local ok, err = pcall(PollutionSolutions2.InitGlobals)
    if not ok then PrintToAll({"pollutionsolutions-err-generic", err}) end
    ForceRefreshAllCollectors()
end

--===================--
-- Utility Functions --
--===================--
function IsPositionEqual(entity, _DatabaseEntity)
    return entity.surface == _DatabaseEntity.surface and entity.position.x == _DatabaseEntity.position.x and entity.position.y == _DatabaseEntity.position.y
end

function Distance(a, b)
    local dx = a.position.x - b.position.x
    local dy = a.position.y - b.position.y
    return math.sqrt(dx * dx + dy * dy)
end

function IsEnemyNear(entity, radius)
    local entities = entity.surface.find_entities_filtered{
        position=entity.position,
        radius=radius,
        type={"unit", "turret"},
        force="enemy",
    }
    for _, nearby in pairs(entities) do
        if nearby.health > 0 then
            return true
        end
    end	
    return false
end

--====================--
-- Loot Functionality --
--====================--
function EntityDied(event)
    local alien = event.entity
    if not (alien and alien.valid) then return end
    local surface = alien.surface
    
    if alien.force ~= game.forces.enemy or not event.force then return end
    if storage.nestsKilled == nil then storage.nestsKilled = 0 end
    if storage.spilledLoot == nil then storage.spilledLoot = {} end
    if storage.lootToCheck == nil then storage.lootToCheck = {} end
    
    local loot = {name="", count=0}
    local quantity = 0.0
    local canSpawnLoot = not (surface.platform and settings.startup["zpollution-xenomass-in-space"].value == false)

    if canSpawnLoot then
        if alien.type == "unit" then
            local blueAverage = settings.global["zpollution-blue-per-alien"].value
            if blueAverage >= 1 then
                quantity = 2*math.random() * blueAverage
                loot = {name="blue-xenomass", count=math.floor(quantity+0.5)}
            elseif blueAverage > math.random() then
                loot = {name="blue-xenomass", count=1}
            end
            
        elseif alien.type == "turret" then
            quantity = 2*math.random() * 20
            loot = {name="blue-xenomass", count=math.floor(quantity+0.5)}
        elseif alien.type == "unit-spawner" then
            storage.nestsKilled = storage.nestsKilled + 1
            quantity = settings.global["zpollution-red-per-alien"].value / storage.nestsKilled
            loot = {name="red-xenomass", count=math.ceil(quantity)}
        end
    end

    local safetyRadius = settings.global["zpollution-pickup-safety-radius"].value
    local isArtillery = (event.cause ~= nil) and (event.cause.type == "artillery-wagon" or event.cause.type == "artillery-turret" or event.cause.type == "artillery-projectile")
    
    if loot.count >= 1 then
        if safetyRadius == 0 or isArtillery then
            alien.surface.spill_item_stack({
                position = alien.position,
                stack = loot,
                enable_looted = true,
                force = event.force,
            })
            return
        else
            alien.surface.spill_item_stack({
                position = alien.position,
                stack = loot,
                enable_looted = true,
            })
            local nearItems = alien.surface.find_entities_filtered{
                    position=alien.position,
                    radius=5,
                    name="item-on-ground"
            }
            for _,checkLoot in pairs(nearItems) do
                if checkLoot.stack.name == loot.name and checkLoot.to_be_deconstructed(event.force) == false then
                    if storage.spilledLoot[checkLoot] == nil then
                        checkLoot.to_be_looted = true
                        storage.spilledLoot[checkLoot] = {force=event.force}
                    end
                end
            end
        end
    end

    if safetyRadius == 0 or IsEnemyNear(alien, 2 * safetyRadius) then return end

    for checkLoot,info in pairs(storage.spilledLoot) do
        if not checkLoot.valid then
            storage.spilledLoot[checkLoot] = nil
        else
            if Distance(alien, checkLoot) < safetyRadius then
                checkLoot.to_be_looted = true
                checkLoot.order_deconstruction(info.force)
                storage.spilledLoot[checkLoot] = nil
            end
        end
    end
    
    storage.lootToCheck = {}
    for checkLoot,_ in pairs(storage.spilledLoot) do
        storage.lootToCheck[checkLoot] = true
    end
    for checkLoot,_ in pairs(storage.lootToCheck) do
        if storage.lootToCheck[checkLoot] == true then
            AttemptMarkForPickup(checkLoot, safetyRadius)
        end
    end
end

function AttemptMarkForPickup(thisLoot, safetyRadius)
    local enemyNear = IsEnemyNear(thisLoot, safetyRadius)
    local halfRadius = safetyRadius / 2
    for checkLoot,v in pairs(storage.lootToCheck) do
        if storage.lootToCheck[checkLoot] == true then
            if Distance(thisLoot, checkLoot) < halfRadius then
                if not enemyNear then
                    MarkForPickup(checkLoot)
                end
                storage.lootToCheck[checkLoot] = nil
            end
        end
    end
end

function MarkForPickup(thisLoot)
    if not thisLoot.valid then
        storage.lootToCheck[thisLoot] = nil
        storage.spilledLoot[thisLoot] = nil
        return
    end
    if storage.spilledLoot[thisLoot] == nil then
        return
    end
    local force = storage.spilledLoot[thisLoot].force
    if force == game.forces.neutral or force == game.forces.enemy then
        for _, targetForce in pairs(game.forces) do
            thisLoot.order_deconstruction(targetForce)
        end
    else
        thisLoot.order_deconstruction(force)
    end
    storage.spilledLoot[thisLoot] = nil
end

--=================================--
-- Pollution Destruction Functions --
--=================================--
function DisperseCollectedPollution(entity, surface, position)
    if not (entity and entity.valid) then return end
    if entity.fluidbox then
        for k=1, #entity.fluidbox, 1 do
            if entity.fluidbox[k] then
                local storedFluid = entity.fluidbox[k]
                local isTrackedFluid = storedFluid.name == POLLUTED_AIR_NAME or storedFluid.name == TOXIC_SLUDGE_NAME
                if isTrackedFluid then
                    ConvertFluidToPollution(surface, position, storedFluid.name, storedFluid.amount, true)
                    storedFluid.amount = 0.0001
                    entity.fluidbox[k] = storedFluid
                end
            end
        end
    end
end

function ConvertFluidToPollution(surface, position, _Type, _Amount, _DoDisperse)
    _DoDisperse = _DoDisperse or false
    local convertedAmount = _Amount
    if _Type == POLLUTED_AIR_NAME then
        convertedAmount = _Amount  * EMISSIONS_PER_AIR
    elseif _Type == TOXIC_SLUDGE_NAME then
        convertedAmount = _Amount  * EMISSIONS_PER_AIR * AIR_PER_SLUDGE
    else
        _DoDisperse = false
    end
    if _DoDisperse then surface.pollute(position, convertedAmount) end
    return convertedAmount
end

--======================--
-- Toxic Dump Functions --
--======================--
function AddToxicDump(entity)
    table.insert( storage.toxicDumps, {position = entity.position, surface = entity.surface} )
end

function RemoveToxicDump(entity)
    for key, _DatabaseEntity in pairs(storage.toxicDumps) do
        -- Restored proper IsPositionEqual check to fix the memory leak/ghost entity bug
        if IsPositionEqual(entity, _DatabaseEntity) then
            DisperseCollectedPollution(entity, _DatabaseEntity.surface, entity.position)
            table.remove(storage.toxicDumps, key)
            break
        end
    end
end

function IsToxicDump(entity)
    return entity.name == TOXIC_DUMP_NAME
end

function OnTick_ToxicDumps(event)
    if storage.toxicDumps == nil or not next(storage.toxicDumps) then return end
    for k, v in pairs(storage.toxicDumps) do
        local entities = v.surface.find_entities_filtered{area = {{v.position.x - .25, v.position.y - .25}, {v.position.x + .25, v.position.y + .25}}, name = TOXIC_DUMP_NAME}
        for _,entity in pairs(entities) do
            if entity and entity.valid and entity.fluidbox and entity.fluidbox[1] and (entity.fluidbox[1].name == POLLUTED_AIR_NAME or entity.fluidbox[1].name == TOXIC_SLUDGE_NAME) then
                local capacity = entity.fluidbox.get_capacity(1)
                local storedFluid = entity.fluidbox[1]
                local fillPercent = storedFluid.amount / capacity
                
                -- Restored the original author's cloud and smoke visual logic
                if fillPercent > TOXIC_DUMP_FILLPERCENT and storedFluid.amount > 1 then
                    local pollutionToDump = storedFluid.amount
                    if storedFluid.name == POLLUTED_AIR_NAME then
                        pollutionToDump = storedFluid.amount * (1-(TOXIC_DUMP_CONSUME_PERCENT/AIR_PER_SLUDGE))
                    elseif storedFluid.name == TOXIC_SLUDGE_NAME then
                        pollutionToDump = storedFluid.amount * (1-(TOXIC_DUMP_CONSUME_PERCENT))
                    end
                    ConvertFluidToPollution(v.surface, entity.position, storedFluid.name, pollutionToDump, true)
                    storedFluid.amount = 0.0001
                    entity.fluidbox[1] = storedFluid
                    
                    local smokeNum = math.max(math.random(TOXIC_DUMP_SMOKE_MIN, TOXIC_DUMP_SMOKE_MAX),1)
                    for i=1,smokeNum,1 do
                        v.surface.create_trivial_smoke{
                            name = 'dump-smoke',
                            position = {entity.position.x+math.random(-0.75,0.75),entity.position.y+math.random(-0.75,0.75)},
                        }
                    end
                    local cloudToUse = TOXIC_DUMP_CLOUD_SMALL
                    if fillPercent > TOXIC_DUMP_CLOUD_LARGE_PERCENT then
                        cloudToUse = TOXIC_DUMP_CLOUD_LARGE
                    elseif fillPercent > TOXIC_DUMP_CLOUD_MEDIUM_PERCENT then
                        cloudToUse = TOXIC_DUMP_CLOUD_MEDIUM
                    end
                    for i = 1,math.max(math.ceil(fillPercent * TOXIC_DUMP_CLOUDS),1),1 do
                        v.surface.create_entity({
                            name=cloudToUse,
                            amount=1,
                            force=entity.force,
                            position={entity.position.x+0.01,entity.position.y+0.01},
                        })
                    end
                end
            end
        end
    end
end

--===============================--
-- Pollution Collector Functions --
--===============================--
function IsPollutionCollector(entity)
    return entity.name == POLLUTION_COLLECTOR_NAME
end

function AddPollutionCollector(entity)
    storage.collectors[entity.unit_number] = entity
end

function RemovePollutionCollector(entity)
    DisperseCollectedPollution(entity, entity.surface, entity.position)
    storage.collectors[entity.unit_number] = nil
end

function CollectPollution(entity, surface)
    local contents = entity.fluidbox[1]
    if contents == nil then
        contents = { name = POLLUTED_AIR_NAME, amount = 0.0000001 }
    end
    
    local capacityRemaining = entity.fluidbox.get_capacity(1) - contents.amount		
    if capacityRemaining <= 0 then return end

    local neighbors = GetPollutionNeighbors(surface, entity.position)
    local maxCollection = 0
    for x = -1,1 do
        for y = -1,1 do
            if neighbors[x] and neighbors[x][y] then 
                maxCollection = maxCollection + neighbors[x][y].maxCollection 
            end
        end
    end
    
    if maxCollection <= 0 then return end

    local collectionMultiplier = 1
    if capacityRemaining < maxCollection then
        collectionMultiplier = capacityRemaining / maxCollection
    end

    local totalCollected = 0
    for x = -1,1 do
        for y = -1,1 do
            if neighbors[x] and neighbors[x][y] and neighbors[x][y].maxCollection > 0 then
                local emissionChange = collectionMultiplier * neighbors[x][y].maxCollection
                surface.pollute(neighbors[x][y].position, -1 * emissionChange)
                totalCollected = totalCollected + (emissionChange / EMISSIONS_PER_AIR)
            end
        end
    end

    totalCollected = totalCollected or 0
    if entity.valid and type(totalCollected) == "number" and totalCollected > 0 and totalCollected == totalCollected and totalCollected ~= math.huge and totalCollected ~= -math.huge then
        local amountToInsert = totalCollected
        if amountToInsert < 0.0001 then amountToInsert = 0.0001 end
        if amountToInsert > 0 then
            entity.insert_fluid({name = POLLUTED_AIR_NAME, amount = amountToInsert})
        end
    end
end

function GetPollutionNeighbors(surface, position)
    local neighbors = {}
    local pollutionRemaining = settings.global["zpollution-pollution-remaining"].value
    local collectorsRequired = settings.global["zpollution-collectors-required"].value
    
    local atm_multiplier = 1
    if surface.platform then
        atm_multiplier = 0
    else
        local status, props = pcall(function() return surface.surface_properties end)
        if status and props and type(props) == "table" and props.pressure then
            atm_multiplier = props.pressure / 1000
        end
    end
    
    for nearX = -1,1 do
        neighbors[nearX] = {}
        for nearY = -1,1 do
            neighbors[nearX][nearY] = {}
            neighbors[nearX][nearY].position = {x = position.x + 32*nearX, y = position.y + 32*nearY}
            neighbors[nearX][nearY].pollution = surface.get_pollution(neighbors[nearX][nearY].position)
            neighbors[nearX][nearY].maxCollection = math.max(0, (neighbors[nearX][nearY].pollution - pollutionRemaining) / collectorsRequired) * atm_multiplier
        end
    end
    return neighbors
end

function OnTick_PollutionCollectors(event)
    if storage.collectors == nil or not next(storage.collectors) then return end
    for unit_number,entity in pairs(storage.collectors) do
        if entity.valid then
            CollectPollution(entity, entity.surface)
        else
            storage.collectors[unit_number] = nil
        end
    end
end

--==============--
-- Event Handlers --
--==============--
function OnBuiltEntity(event)
    local entity = event.entity
    if not (entity and entity.valid) then return end
    if IsToxicDump(entity) then AddToxicDump(entity)
    elseif IsPollutionCollector(entity) then AddPollutionCollector(entity) end
end

function OnEntityPreRemoved(event)
    if event.entity and event.entity.valid then
        if IsToxicDump(event.entity) then RemoveToxicDump(event.entity)
        elseif IsPollutionCollector(event.entity) then RemovePollutionCollector(event.entity)
        else DisperseCollectedPollution(event.entity, event.entity.surface, event.entity.position) end
    end
end

function OnTick(event)
    if not session_initialized then
        SessionInit()
        session_initialized = true
    end

    if game.tick % TOXIC_DUMP_INTERVAL == 0 then OnTick_ToxicDumps(event) end
    if game.tick % settings.global["zpollution-collection-interval"].value == 0 then OnTick_PollutionCollectors(event) end
end

--==============--
-- Event Registrations --
--==============--
script.on_init(function() 
    local ok, err = pcall(PollutionSolutions2.InitGlobals)
    if not ok then PrintToAll({"pollutionsolutions-err-generic", err}) end
end)

script.on_configuration_changed(function()
    local ok, err = pcall(PollutionSolutions2.InitGlobals)
    if not ok then PrintToAll({"pollutionsolutions-err-generic", err}) end
end)

script.on_event(defines.events.on_tick, OnTick)

-- Placement Events
script.on_event(defines.events.on_built_entity, OnBuiltEntity)
script.on_event(defines.events.on_robot_built_entity, OnBuiltEntity)
script.on_event(defines.events.on_space_platform_built_entity, OnBuiltEntity)
script.on_event(defines.events.script_raised_built, OnBuiltEntity)
script.on_event(defines.events.script_raised_revive, OnBuiltEntity)

-- Removal Events
script.on_event(defines.events.on_pre_player_mined_item, OnEntityPreRemoved)
script.on_event(defines.events.on_robot_pre_mined, OnEntityPreRemoved)
script.on_event(defines.events.script_raised_destroy, OnEntityPreRemoved)

-- Death Event (handles both cleanup and loot)
script.on_event(defines.events.on_entity_died, function(event) 
    OnEntityPreRemoved(event) 
    EntityDied(event) 
end)