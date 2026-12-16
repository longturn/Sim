local json = require("json")
local Route = require("ResourceRoutes.Route")

local ResourceRoutes = {}
ResourceRoutes.Route = Route

function register_signal(event_name, callback_name)
  if signal.defined(event_name, callback_name) then
    signal.remove(event_name, callback_name)
  end
  signal.connect(event_name, callback_name)
end

function tile_top_unit(tile)
  local next_unit = tile:units_iterate()
  return next_unit()
end

function tile_owner(tile)
  if tile.owner then return tile.owner end
  if tile:city() then return tile:city().owner end
  if tile_top_unit(tile) then return tile_top_unit(tile).owner end
  return nil
end

function tile_tag(tile)
  return string.format("(%d, %d)", tile.nat_x, tile.nat_y)
end

function unit_tag(unit)
  if not unit or not unit:exists() then return "no unit" end
  return string.format("%s %s [id:%d]",
                       player_tag(unit.owner), unit.utype:rule_name(), unit.id)
end

function player_tag(player)
  if not player or not player:exists() then return "no-one" end
  return string.format("%s [%s #%d]",
                       player.nation:rule_name(), player.name, player.id)
end

function ResourceRoutes:load_state()
  self:log("resource_routes_io", "Loaded state = %s",
                                _G["resource_routes_json"])
  local state = json.decode(_G["resource_routes_json"] or "{}")
  local routes = state.routes or {}
  self.by_start_tile = {}
  self.by_end_tile = {}
  self.by_resource_unit = {}
  for _, route_data in ipairs(routes) do
    local route = Route.deserialise(route_data)
    self.by_start_tile[route.start_tile] = route
    if route.end_tile then
      self.by_end_tile[route.end_tile] = route
    end
    if route.resource_unit then
      self.by_resource_unit[route.resource_unit] = route
    end
  end
end

function ResourceRoutes:save_state()
  local state = {}
  state.routes = {}
  for tile, route in pairs(self.by_start_tile) do
    table.insert(state.routes, route:serialise())
  end
  _G["resource_routes_json"] = json.encode(state)
  self:log("resource_routes_io", "Save state = %s", _G["resource_routes_json"])
end

function ResourceRoutes:get_route_by_start_tile(tile)
  if not self.by_start_tile then self:load_state() end
  return self.by_start_tile[tile]
end

function ResourceRoutes:get_route_by_end_tile(tile)
  if not self.by_end_tile then self:load_state() end
  return self.by_end_tile[tile]
end

function ResourceRoutes:get_route_by_resource_unit(unit)
  if not self.by_resource_unit then self:load_state() end
  return self.by_resource_unit[unit]
end

function ResourceRoutes:unit_is_building_warehouse(unit)
  if unit.unit_class ~= find.unit_class("Resource") then return false end
  if unit.activity_name ~= "Base" then return false end
  return unit.activity_target_name == "Warehouse"
end

function ResourceRoutes:tile_get_route_of_warehouse_construction(tile)
  for unit in tile:units_iterate() do
    local route = self:get_route_by_resource_unit(unit)
    if route and self:unit_is_building_warehouse(unit) then
      return route
    end
  end
  return nil
end

function ResourceRoutes:valid_warehouse_tile(tile)
  if self:get_route_by_start_tile(tile) ~= nil then return false end
  if self:get_route_by_end_tile(tile) ~= nil then return false end
  local primary = tile:primary_resource_name()
  if primary == nil then return true end
  if not tile:has_extra(primary) then return true end
  return primary == "Resources"
end

function ResourceRoutes:log(category, format_str, ...)
  if not _G[category .. "_logging"] then return end
  log.normal("[%s] %s", category, string.format(format_str, ...))
end

function ResourceRoutes:log_normal(format_str, ...)
  return self:log("resource_routes", format_str, ...)
end

function ResourceRoutes:create_warehouse_check(tile)
  local route = self:tile_get_route_of_warehouse_construction(tile)
  if not route then return end
  if route:warehouse_exists() then return end
  if not self:valid_warehouse_tile(tile) then return end
  local unit = route.resource_unit
  local owner = unit.owner
  local unit_id = unit.id
  local unit_link = unit:tile_link_text()
  self.by_resource_unit[unit] = nil
  route:create_warehouse()
  self.by_end_tile[route.end_tile] = route
  notify.event(owner, tile, E.CARAVAN_ACTION,
               "%s [id:%d] was successfully delivered to a warehouse.",
               unit_link, unit_id)
  self:log_normal("Warehouse created for %s", route:tag())
end

function ResourceRoutes:extractor_created_check(tile)
  if not tile:has_extra("Extractor") then return end
  if self:get_route_by_start_tile(tile) ~= nil then return end
  local route = Route:new{
    start_tile = tile,
    last_owner = tile_owner(tile)
  }
  route:spawn_resource_unit()
  self.by_start_tile[route.start_tile] = route
  self.by_resource_unit[route.resource_unit] = route
  notify.event(route.last_owner, route.start_tile, E.CARAVAN_ACTION,
               "%s [id:%d] has been successfully extracted.",
               route.resource_unit:link_text(), route.resource_unit.id)
  self:log_normal("Extractor created for %s", route:tag())
end

function ResourceRoutes:extractor_lost_check(tile)
  local route = self:get_route_by_start_tile(tile)
  if not route then return end
  if tile:has_extra("Extractor") and
      tile:has_extra(tile:primary_resource_name()) then
    return
  end
  self:log_normal("Extractor lost for %s", route:tag())
  if route.end_tile then
    local owner = tile_owner(route.start_tile)
    if owner then
      notify.event(owner, route.start_tile, E.CARAVAN_ACTION,
                   "%s route from %s to %s was cancelled.",
                   tile:primary_resource_name(), route.start_tile.link_text,
                   route.end_tile.link_text)
    end
    owner = tile_owner(route.end_tile)
    if owner then
      notify.event(owner, route.end_tile, E.CARAVAN_ACTION,
                   "%s route from %s to %s was cancelled.",
                   tile:primary_resource_name(), route.start_tile.link_text,
                   route.end_tile.link_text)
    end
    self.by_end_tile[route.end_tile] = nil
  end
  if route.resource_unit then
    local unit = route.resource_unit
    notify.event(unit.owner, unit.tile, E.CARAVAN_ACTION,
                 "Prospective %s route from %s was cancelled.",
                 tile:primary_resource_name(), route.start_tile.link_text)
    self.by_resource_unit[route.resource_unit] = nil
  end
  route:cancel()
  self.by_start_tile[tile] = nil
end

function ResourceRoutes:warehouse_lost_check(tile)
  local route = self:get_route_by_end_tile(tile)
  if not route then return end
  if route:warehouse_exists() then return end
  local owner = tile_owner(route.end_tile)
  notify.event(owner, tile, E.CARAVAN_ACTION,
               "%s route from %s to %s is ready to be moved.",
               route:resource_name(), route.start_tile.link_text,
               route.end_tile.link_text)
  self:log_normal("Warehouse lost for %s", route:tag())
  self.by_end_tile[route.end_tile] = nil
  route:move_warehouse()
  self.by_resource_unit[route.resource_unit] = route
  self:log_normal("  - now is %s", route:tag())
end

function ResourceRoutes:turn_begin()
  for tile in find.tiles_iterate() do
    self:create_warehouse_check(tile)
    self:extractor_created_check(tile)
    self:extractor_lost_check(tile)
    self:warehouse_lost_check(tile)
  end
  self:save_state()
end

function ResourceRoutes:unit_moved(unit, from, to)
  local route = self:get_route_by_start_tile(to)
  if not route then return end
  if route.last_owner == unit.owner then return end
  for other in to:units_iterate() do
    if other.owner == route.last_owner then return end
  end
  self:log_normal("Extractor captured of %s", route:tag())
  if route.end_tile then
    notify.event(unit.owner, route.start_tile, E.CARAVAN_ACTION,
                 "You have seized control of the extractor for the " ..
                 "%s %s route from %s to %s.",
                 route.last_owner.nation:name_translation(),
                 route:resource_type(),
                 route.start_tile.link_text, route.end_tile.link_text)
    notify.event(route.last_owner, route.start_tile, E.CARAVAN_ACTION,
                 "The %s have seized control of the extractor for " ..
                 "your %s route from %s to %s.",
                 unit.owner.nation:plural_translation(),
                 route.start_tile:primary_resource_name(),
                 route.start_tile.link_text, route.end_tile.link_text)
  elseif route.resource_unit then
    local owner = route.resource_unit.owner
    notify.event(unit.owner, route.start_tile, E.CARAVAN_ACTION,
                 "You have seized control of the extractor for the " ..
                 " prospective %s %s route from %s.",
                 owner.nation:name_translation(),
                 route.start_tile:primary_resource_name(),
                 route.start_tile.link_text)
    notify.event(owner, route.start_tile, E.CARAVAN_ACTION,
                 "The %s have seized control of the extractor for " ..
                 "your prospective %s route from %s.",
                 unit.owner.nation:plural_translation(),
                 route.start_tile:primary_resource_name(),
                 route.start_tile.link_text, route.end_tile.link_text)
    notify.event(owner, route.resource_unit.tile, E.CARAVAN_ACTION,
                 "You still control the %s unless the extractor is pillaged.",
                 route.resource_unit:link_text())
  end
  route.last_owner = tile_owner(route.start_tile)
  self:save_state()
end

function ResourceRoutes:find_unassigned_resource_on_tile(tile)
  local resource = find.unit_class("Resource")
  for unit in tile:units_iterate() do
    if unit.unit_class == resource and
        not self:get_route_by_resource_unit(unit) then
      return unit
    end
  end
  return nil
end

function ResourceRoutes:unit_lost(unit, player, reason)
  if unit.unit_class ~= find.unit_class("Resource") then return end
  local route = self:get_route_by_resource_unit(unit)
  if not route then return end
  if reason == "captured" then
    self:log_normal("Resource captured for %s", route:tag())
    local new_unit = self:find_unassigned_resource_on_tile(unit.tile)
    notify.event(unit.owner, unit.tile, E.CARAVAN_ACTION,
                 "Your %s from %s was taken by the %s.",
                 route:resource_name(), route.start_tile.link_text,
                 new_unit.owner.nation:plural_translation())
    notify.event(new_unit.owner, new_unit.tile, E.CARAVAN_ACTION,
                 "You have taken the %s %s.",
                 unit.owner.nation:name_translation(), route:resource_name())
    self.by_resource_unit[route.resource_unit] = nil
    route.resource_unit = new_unit
    self.by_resource_unit[route.resource_unit] = route
    self:log_normal("  - Now is %s", route:tag())
  else
    self:log_normal("Resource %s for %s", reason, route:tag())
    notify.event(unit.owner, unit.tile, E.CARAVAN_ACTION,
                 "Your %s from %s was lost en-route to the destination.",
                 unit:tile_link_text(), route.start_tile.link_text)
    self.by_resource_unit[route.resource_unit] = nil
    route:spawn_resource_unit()
    self.by_resource_unit[route.resource_unit] = route
    local owner = tile_owner(route.start_tile)
    if owner == unit.owner then
      notify.event(owner, route.start_tile, E.CARAVAN_ACTION,
                   "A new %s has spawned at %s ready to be collected.",
                   route.resource_unit:link_text(),
                   route.start_tile.link_text)
    else
      notify.event(owner, route.start_tile, E.CARAVAN_ACTION,
                   "You have seized control over the %s for the " ..
                   "prospective route from %s",
                   route.resource_unit:link_text(),
                   route.start_tile.link_text)
    end
    self:log_normal("  - Now is %s", route:tag())
  end
  self:save_state()
end

function ResourceRoutes:extractor_info(player, route)
  self:log_normal("%s queried extractor info for %s",
                  player_tag(player), route:tag())
  local ext_owner = tile_owner(route.start_tile)
  if player == ext_owner then
    notify.event(player, route.start_tile, E.CHAT_MSG,
                 "The %s extractor at %s belongs to you.",
                 route.start_tile:primary_resource_name(),
                 route.start_tile.link_text)
    if route.resource_unit and player == route.resource_unit.owner then
      notify.event(player, route.resource_unit.tile, E.CHAT_MSG,
                   "The %s is currently en-route.",
                   route.resource_unit:link_text())
    elseif route.end_tile and player == tile_owner(route.end_tile) then
      notify.event(player, route.end_tile, E.CHAT_MSG,
                   "The %s is delivered to your warehouse at %s.",
                   route.start_tile:primary_resource_name(),
                   route.end_tile.link_text)
    else
      notify.event(player, route.start_tile, E.CHAT_MSG,
                   "The destination is not in your control.")
    end
  else
    notify.event(player, route.start_tile, E.CHAT_MSG,
                 "The %s extractor belongs to the %s.",
                 route.start_tile:primary_resource_name(),
                 ext_owner.nation:plural_translation())
    if route.resource_unit and player == route.resource_unit.owner then
      notify.event(player, route.resource_unit.tile, E.CHAT_MSG,
                   "The %s is in your possession.",
                   route.resource_unit:link_text())
    end
    if route.end_tile and tile_owner(route.end_tile) == player then
      notify.event(player, route.end_tile, E.CHAT_MSG,
                   "You control the warehouse at %s.",
                   route.end_tile.link_text)
    end
  end
  return true
end

function ResourceRoutes:warehouse_info(player, route)
  self:log_normal("%s queried warehouse info for %s",
                  player_tag(player), route:tag())
  local ext_owner = tile_owner(route.start_tile)
  local ware_owner = tile_owner(route.end_tile)
  if player == ware_owner then
    notify.event(player, route.end_tile, E.CHAT_MSG,
                 "The %s warehouse at %s belongs to you.",
                 route.start_tile:primary_resource_name(),
                 route.end_tile.link_text)
    if ext_owner == nil or ext_owner == player then
      notify.event(player, route.start_tile, E.CHAT_MSG,
                   "It receives the %s from the extractor at %s.",
                   route.start_tile:primary_resource_name(),
                   route.start_tile.link_text)
    else
      notify.event(player, route.end_tile, E.CHAT_MSG,
                   "It receives the %s from the %s.",
                   route.start_tile:primary_resource_name(),
                   ext_owner.nation:plural_translation())
    end
  elseif ware_owner then
    notify.event(player, route.end_tile, E.CHAT_MSG,
                 "The %s warehouse at %s belongs to the %s.",
                 route.start_tile:primary_resource_name(),
                 route.end_tile.link_text,
                 ware_owner.nation:plural_translation())
  else
    notify.event(player, route.end_tile, E.CHAT_MSG,
                 "The %s warehouse at %s belongs to no-one.",
                 route.start_tile:primary_resource_name(),
                 route.end_tile.link_text)
  end
  return true
end

function ResourceRoutes:resource_info(player, route)
  self:log_normal("%s queried resource info for %s",
                  player_tag(player), route:tag())
  local unit = route.resource_unit
  local ext_owner = tile_owner(route.start_tile)
  if player == ext_owner then
    notify.event(player, unit.tile, E.CHAT_MSG,
                 "This %s comes from your extractor at %s.",
                 unit:link_text(), route.start_tile.link_text)
  else
    notify.event(player, unit.tile, E.CHAT_MSG,
                 "This %s comes from the %s.",
                 unit:link_text(), ext_owner.nation:plural_translation())
  end
  return true
end

function ResourceRoutes:info(actor, tile)
  local route = self:get_route_by_start_tile(tile)
  if route then return self:extractor_info(actor.owner, route) end
  route = self:get_route_by_end_tile(tile)
  if route then return self:warehouse_info(actor.owner, route) end
  route = self:get_route_by_resource_unit(actor)
  if route then return self:resource_info(actor.owner, route) end
  return false
end

function ResourceRoutes:action_started_unit_tile(action, actor, tile)
  if action == find.action("User Action 2") then -- Info
    return self:info(actor, tile)
  end
  return false
end

function resource_routes_turn_processed_callback()
  signal.remove("pulse", "resource_routes_turn_processed_callback")
  ResourceRoutes:turn_begin()
end

function resource_routes_turn_begin_callback()
  register_signal("pulse", "resource_routes_turn_processed_callback")
end

register_signal("turn_begin", "resource_routes_turn_begin_callback")

function resource_routes_unit_moved_callback(unit, from, to)
  ResourceRoutes:unit_moved(unit, from, to)
end

register_signal("unit_moved", "resource_routes_unit_moved_callback")

function resource_routes_unit_lost_callback(unit, player, reason)
  ResourceRoutes:unit_lost(unit, player, reason)
end

register_signal("unit_lost", "resource_routes_unit_lost_callback")

function resource_routes_action_started_unit_tile_callback(action, actor, tile)
  return ResourceRoutes:action_started_unit_tile(action, actor, tile)
end

register_signal("action_started_unit_tile",
                "resource_routes_action_started_unit_tile_callback")

return ResourceRoutes

