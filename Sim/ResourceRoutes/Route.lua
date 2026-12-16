local Route = {}

function Route:new(o)
  assert(type(o) == "table")
  assert(o.start_tile ~= nil)
  setmetatable(o, self)
  self.__index = self
  return o
end

function Route:resource_name()
  return self.start_tile:primary_resource_name()
end

function Route:warehouse_type()
  return string.format("%s Warehouse", self:resource_name())
end

function Route:warehouse_exists()
  if not self.end_tile then return false end
  return self.end_tile:has_extra(self:warehouse_type())
end

function Route:create_warehouse()
  local unit = assert(self.resource_unit)
  self.resource_unit = nil
  self.end_tile = unit.tile
  local conflicts = {"Resort", "Mine", "Oil Well", "Farmland", "Cultural Site"}
  for _, extra in ipairs(conflicts) do
    unit.tile:remove_extra(extra)
  end
  unit.tile:create_extra(self:warehouse_type())
  unit:kill("used")
end

function Route:move_warehouse()
  self.end_tile:remove_extra(self:warehouse_type())
  self:spawn_resource_unit(self.end_tile)
  self.end_tile = nil
end

function Route:spawn_resource_unit(tile)
  tile = tile or self.start_tile
  local owner = tile_owner(tile)
  local res_type = find.unit_type(self:resource_name())
  local unit = owner:create_unit(tile, res_type, 0, nil, 0)
  self.resource_unit = unit
end

function Route:cancel()
  if self.end_tile then
    self.end_tile:remove_extra(self:warehouse_type())
    self.end_tile = nil
  end
  if self.resource_unit then
    self.resource_unit:kill("disbanded")
    self.resource_unit = nil
  end
  self.start_tile:remove_extra("Extractor")
  self.start_tile = nil
end

function Route:tag()
  if self.resource_unit then
    return string.format("%s %s route from %s on %s at %s",
                         tile_owner(self.start_tile).nation:rule_name(),
                         self:resource_name(), tile_tag(self.start_tile),
                         unit_tag(self.resource_unit),
                         tile_tag(self.resource_unit.tile))
  else
    return string.format("%s %s route from %s to %s owned by %s",
                         tile_owner(self.start_tile).nation:rule_name(),
                         self:resource_name(), tile_tag(self.start_tile),
                         tile_tag(self.end_tile),
                         player_tag(tile_owner(self.end_tile)))
  end
end

function Route:serialise()
  return {
    from = self.start_tile.id,
    to = self.end_tile and self.end_tile.id or nil,
    unit = self.resource_unit and self.resource_unit.id or nil,
    owner = self.last_owner.id
  }
end

function Route.deserialise(o)
  return Route:new {
    start_tile = find.tile(o.from),
    end_tile = o.to and find.tile(o.to) or nil,
    resource_unit = o.unit and find.unit(nil, o.unit) or nil,
    last_owner = find.player(o.owner)
  }
end

return Route

