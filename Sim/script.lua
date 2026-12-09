-- Freeciv - Copyright (C) 2007 - The Freeciv Project
--   This program is free software; you can redistribute it and/or modify
--   it under the terms of the GNU General Public License as published by
--   the Free Software Foundation; either version 2, or (at your option)
--   any later version.
--
--   This program is distributed in the hope that it will be useful,
--   but WITHOUT ANY WARRANTY; without even the implied warranty of
--   MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
--   GNU General Public License for more details.

-- This file is for lua-functionality that is specific to a given
-- ruleset. When freeciv loads a ruleset, it also loads script
-- file called 'default.lua'. The one loaded if your ruleset
-- does not provide an override is default/default.lua.

function city_has_any_building(city)
  local index = 0
  while true do
    local building = find.building_type(index)
    if not building then return false end
    if city:has_building(building) then return true end
    index = index + 1
  end
end

-- Place Ruins at the location of the destroyed city.
function city_destroyed_callback(city, loser, destroyer)
  if not city_has_any_building(city) then return end
  city.tile:create_extra("Ruins", NIL)
  -- continue processing
  return false
end

signal.connect("city_destroyed", "city_destroyed_callback")

-------------------
-- Unit resupply --
-------------------

-- Settings --

-- When modifying this, also see `actionenabler_resupply` in `game.ruleset`.
function is_supplier(unit)
  return unit.utype:has_flag("Supplier")
end

function is_mergeable(unit)
  return unit.utype:has_flag("Mergeable")
end

-- When modifying this, also see `actionenabler_resupply` in `game.ruleset`.
function can_resupply(unit)
  return not unit.utype:has_flag("NonMil")
end

-- How many hitpoints a unit can heal when it uses the Resupply action
function get_resupply_action_max_heal()
  return resupply_action_max_heal or 30
end

-- How many move fragments that a successful resupply or merge action costs
function get_resupply_action_move_cost()
  return resupply_action_move_cost or 9
end

-- End of settings --

-- Capitalise the first letter of the given string
function capitalise(s)
  return s:sub(1, 1):upper() .. s:sub(2)
end

-- A safe wrapper around a player that will retain useful information about
-- them in case they are defeated and removed.
function safe_player(player)
  local o = {
    ref = player,
    id = player.id,
    name = player.name,
    nation = player.nation
  }
  function o:display_tag()
    return string.format("%s of the %s [#%d]",
                         self.name, self.nation:rule_name(), self.id)
  end
  function o:tag()
    return string.format("%s %s [%d]",
                         self.name, self.nation:rule_name(), self.id)
  end
  return o
end

-- A safe wrapper around a unit that will retain useful information about it
-- in case it is removed.
function safe_unit(unit)
  local o = {
    ref = unit,
    id = unit.id,
    safe_owner = safe_player(unit.owner),
    utype = unit.utype,
    tile = unit.tile,
    link_text = unit:link_text(),
    tile_link_text = unit:tile_link_text()
  }
  function o:display_tag(for_player)
    for_player = for_player or self.safe_owner.ref
    local nation = self.safe_owner.ref == for_player and "your" or
        self.safe_owner.nation:rule_name()
    local link_text = self.ref and self.ref:exists() and self.link_text or
        self.tile_link_text
    return string.format("%s %s [id:%d]", nation, link_text, self.id)
  end
  function o:tag()
    local nation = self.safe_owner.nation:rule_name()
    local type_name = self.utype:rule_name()
    return string.format("%s %s [id:%d]", nation, type_name, self.id)
  end
  return o
end

-- Information to display about a unit in notification messages.
function unit_display_tag(unit, for_player)
  return safe_unit(unit):display_tag(for_player)
end

-- How to display a unit in server log messages.
function unit_tag(unit)
  return safe_unit(unit):tag()
end

-- How many hitpoints the unit needs.
function unit_supplies_needed(unit)
  return unit.utype.hp - unit.hp
end

-- Find the supplier with the fewest supplies remaining on the given tile.
function best_supplier(tile)
  local best = nil
  for unit in tile:units_iterate() do
    if is_supplier(unit) and (not is_mergeable(unit)) and
        (not unit:transporter()) then
      if best == nil or best.hp > unit.hp then
        best = unit
      end
    end
  end
  return best
end

-- Check if the tile contains only supply units
function tile_has_only_suppliers(tile)
  for unit in tile:units_iterate() do
    if not is_supplier(unit) then
      return false
    end
  end
  return true
end

-- How many hitpoints all suppliable units on the tile need.
function tile_supplies_needed(tile)
  local total = 0
  for unit in tile:units_iterate() do
    if can_resupply(unit) and not is_supplier(unit) then
      total = total + unit_supplies_needed(unit)
    end
  end
  return total
end

-- Transfer supplies from the supplier to the unit up to the given amount.
function resupply_by_amount(unit, supplier, amount)
  local heal = math.min(amount, supplier.hp, unit_supplies_needed(unit))
  if heal <= 0 then return 0 end -- No resupply needed
  edit.unit_recover_hp(unit, heal)
  edit.unit_damage_hp(supplier, heal, "used", unit.owner)
  return heal
end

-- Transfer all supplies possible from the supplier to all suppliable units on
-- the tile, in round-robin order.
function resupply_tile(supplier)
  local received = {}
  while tile_supplies_needed(supplier.tile) > 0 do
    for unit in supplier.tile:units_iterate() do
      if can_resupply(unit) and not is_supplier(unit) then
        local heal = resupply_by_amount(unit, supplier, 1)
        received[unit] = (received[unit] or 0) + heal
        if not supplier:exists() then
          return received -- Supply unit is exhausted
        end 
      end
    end
  end
  return received
end

-- Unit action to resupply at the targetted supply unit.
function resupply_action_handler(action, actor, target)
  if action:rule_name() ~= "User Action 1" then return end -- Resupply
  if actor == target then
    notify.event(actor.owner, actor.tile, E.UNIT_ILLEGAL_ACTION,
                 "Units cannot resupply or merge with themselves.")
    return true
  end
  local is_merge = is_mergeable(target) and target.utype == actor.utype
  if (is_merge or (is_supplier(target) and can_resupply(actor))) then
    local safe_target = safe_unit(target)
    local max_heal = get_resupply_action_max_heal()
    local heal = resupply_by_amount(actor, target, max_heal)
    actor:moves_left_add(-get_resupply_action_move_cost())
    local target_owner = safe_target.safe_owner.ref
    local target_tile = safe_target.tile
    if is_merge and target:exists() then
      notify.event(actor.owner, actor.tile, E.UNIT_ACTION_ACTOR_SUCCESS,
                   "%s transferred %d hitpoints to %s.",
                   capitalise(safe_target:display_tag(actor.owner)), heal,
                   unit_display_tag(actor))
      if target_owner and target_owner:exists() and
          actor.owner ~= target_owner then
        notify.event(target_owner, target_tile, E.UNIT_ACTION_ACTOR_SUCCESS,
                     "%s transferred %d hitpoints to %s.",
                     safe_target:display_tag(), heal,
                     unit_display_tag(actor, target_owner))
      end
    elseif is_merge then
      notify.event(actor.owner, actor.tile, E.UNIT_ACTION_ACTOR_SUCCESS,
                   "%s merged into %s transferring %d hitpoints.",
                   capitalise(safe_target:display_tag(actor.owner)),
                   unit_display_tag(actor), heal)
      if target_owner and target_owner:exists() and
          actor.owner ~= target_owner then
        notify.event(target_owner, target_tile, E.UNIT_ACTION_ACTOR_SUCCESS,
                     "%s merged into %s transferring %d hitpoints.",
                     capitalise(safe_target:display_tag()),
                     unit_display_tag(actor, target_owner), heal)
      end
    elseif target:exists() then
      notify.event(actor.owner, actor.tile, E.UNIT_ACTION_ACTOR_SUCCESS,
                   "%s resupplied %s by %d hitpoints.",
                   capitalise(safe_target:display_tag(actor.owner)),
                   unit_display_tag(actor), heal)
      if target_owner and target_owner:exists() and
          actor.owner ~= target_owner then
        notify.event(target_owner, target_tile, E.UNIT_ACTION_ACTOR_SUCCESS,
                     "%s resupplied %s by %d hitpoints.",
                     capitalise(safe_target:display_tag()),
                     unit_display_tag(actor, target_owner), heal)
      end
    else
      notify.event(actor.owner, actor.tile, E.UNIT_ACTION_ACTOR_SUCCESS,
                   "%s gave the last %d hitpoints of their supplies to %s.",
                   capitalise(safe_target:display_tag(actor.owner)), heal,
                   unit_display_tag(actor))
      if target_owner and target_owner:exists() and
          actor.owner ~= target_owner then
        notify.event(target_owner, target_tile, E.UNIT_ACTION_ACTOR_SUCCESS,
                     "%s gave the last %d hitpoints of their supplies to %s.",
                     capitalise(safe_target:display_tag()), heal,
                     unit_display_tag(actor, target_owner))
      end
    end
    return true
  elseif not is_mergeable(actor) and not can_resupply(actor) then
    log.error(
      "Misconfigured action_enabler for resupply. %s is not a valid actor",
      unit_tag(actor)
    )
  elseif not is_mergeable(target) and not is_supplier(target) then
    log.error(
      "Misconfigured action_enabler for resupply. %s is not a valid target", 
      unit_tag(target)
    )
  elseif not is_supplier(target) and target.utype ~= actor.utype then
    local target_type = target.utype:rule_name()
    notify.event(actor.owner, actor.tile, E.UNIT_ILLEGAL_ACTION,
      "A %s can only merge into another %s not resupply a %s",
      target_type, target_type, actor.utype:rule_name()
    )
  elseif not can_resupply(actor) and target.utype ~= actor.utype then
    local actor_type = actor.utype:rule_name()
    notify.event(actor.owner, actor.tile, E.UNIT_ILLEGAL_ACTION,
      "A %s can only merge with another %s not receive supply from a %s",
      actor_type, actor_type, target.utype:rule_name()
    )
  else
    log.error("This should be unreachable. actor=%s, target=%s", 
              unit_tag(actor), unit_tag(target))
  end
end
signal.connect("action_started_unit_unit", "resupply_action_handler")

-- Automatic resupply at turn start
function auto_resupply_tile(tile)
  if tile:num_units() <= 1 then return end -- Skip empty tiles
  local supplier = best_supplier(tile)
  while supplier and supplier:exists() do
    local old_hp = supplier.hp
    local safe_supplier = safe_unit(supplier)
    local received = resupply_tile(supplier)
    for unit, heal in pairs(received) do
      if heal > 0 then
        notify.event(unit.owner, unit.tile, E.MY_UNIT_WAS_HEALED,
                     "%s received supplies from %s restoring %d hitpoints.",
                     capitalise(unit_display_tag(unit)),
                     safe_supplier:display_tag(unit.owner), heal)
      end
    end
    local supply_tag = safe_supplier:display_tag()
    local supply_owner = safe_supplier.safe_owner.ref
    local supply_tile = safe_supplier.tile
    if supply_owner and supply_owner:exists() then
      for unit, heal in pairs(received) do
        if heal > 0 and unit.owner ~= supply_owner then
          notify.event(supply_owner, supply_tile, E.MY_UNIT_DID_HEAL,
                       "%s resupplied %s for %d hitpoints.",
                       capitalise(supply_tag),
                       unit_display_tag(unit, supply_owner), heal)
        end
      end
      if supplier:exists() then
        return -- All units must have been fully supplied if this still exists
      else
        notify.event(supply_owner, supply_tile, E.MY_UNIT_DID_HEAL,
                     "%s was exhausted after resupplying local units " ..
                     "for %d hitpoints.",
                     capitalise(supply_tag), old_hp)
        supplier = best_supplier(tile) -- If exhausted, get the next best supplier
      end
    end
  end
end

function auto_resupply_phase()
  for tile in whole_map_iterate() do
    auto_resupply_tile(tile)
  end
end
signal.connect("turn_begin", "auto_resupply_phase")

--------------------------
-- End of Unit Resupply --
--------------------------

