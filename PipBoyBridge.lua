local ADDON = "PipBoyBridge"

PipBoyBridgeDB = PipBoyBridgeDB or {}

local defaults = {
  enabled = true,
  rate = 0.5,
  overlay_rate = 1.0,
  bind_ip = "0.0.0.0",
  bind_port = 38442,
  auto_bind = true,
  bind_key = "F8",
}

local OVERLAY_HEARTBEAT_SEC = 8
local BAG_DEBOUNCE_SEC = 0.20
local BAG_HEARTBEAT_SEC = 20
local EQUIP_RATE_SEC = 2.0
local EQUIP_HEARTBEAT_SEC = 10.0
local STATS_RATE_SEC = 2.0
local STATS_HEARTBEAT_SEC = 10.0
local QUEST_MARKER_RATE_SEC = 2.0
local QUEST_MARKER_HEARTBEAT_SEC = 8.0
local QUEST_MARKER_MAX = 180
local QUEST_FILTER_GRAY_ICONS = true
local QUEST_LOG_RATE_SEC = 2.0
local QUEST_LOG_HEARTBEAT_SEC = 8.0
local QUEST_LOG_MAX = 40
local QUEST_LOG_OBJ_MAX = 8
local QUEST_LOG_TEXT_MAX = 128

local _, _, _, client_build = GetBuildInfo()
client_build = tonumber(client_build) or 11200

local state = {
  elapsed = 0,
  overlay_elapsed = 0,
  overlay_retry_elapsed = 0,
  overlay_retry_map = "",
  initialized = false,
  last_overlay_hash = "",
  last_overlay_map = "",
  last_x = nil,
  last_y = nil,
  last_move_facing = nil,
  rotate_minimap = false,
  minimaparrow = nil,
  ime_focus = false,
  ime_box = nil,
  ime_box_name = "",
  chat_hooked = false,
  last_ime_seq = 0,
  last_item_use_seq = 0,
  last_item_use_ok = true,
  last_item_use_warn = 0,
  last_publish_ok = true,
  last_publish_warn = 0,
  last_overlay_send_time = 0,
  bag_dirty = true,
  bag_debounce_elapsed = 0,
  bag_rev = 0,
  last_bag_hash = "",
  last_bag_send_time = 0,
  last_bag_item_count = 0,
  last_bag_publish_ok = true,
  last_bag_warn = 0,
  equip_elapsed = 0,
  equip_dirty = true,
  last_equip_hash = "",
  last_equip_send_time = 0,
  last_equip_publish_ok = true,
  last_equip_warn = 0,
  last_equip_count = 0,
  last_equip_yellow = 0,
  last_equip_red = 0,
  stats_elapsed = 0,
  stats_dirty = true,
  last_stats_hash = "",
  last_stats_send_time = 0,
  last_stats_publish_ok = true,
  last_stats_warn = 0,
  last_stats_count = 0,
  quest_elapsed = 0,
  quest_dirty = true,
  last_quest_hash = "",
  last_quest_send_time = 0,
  last_quest_publish_ok = true,
  last_quest_warn = 0,
  last_quest_count = 0,
  last_quest_filtered_available = 0,
  last_quest_filtered_complete = 0,
  questlog_elapsed = 0,
  questlog_dirty = true,
  last_questlog_hash = "",
  last_questlog_send_time = 0,
  last_questlog_publish_ok = true,
  last_questlog_warn = 0,
  last_questlog_count = 0,
}

local frame = CreateFrame("Frame", "PipBoyBridgeFrame")

BINDING_HEADER_PIPBOYBRIDGE = "PipBoyBridge"
BINDING_NAME_PIPBOY_USE_QUEUED_ITEM = "Use Queued PipBoy Item"

local function msg(text)
  if DEFAULT_CHAT_FRAME then
    DEFAULT_CHAT_FRAME:AddMessage("|cff66ccff" .. ADDON .. "|r: " .. tostring(text))
  end
end

local function clamp_rate(v)
  if v < 0.5 then
    return 0.5
  end
  if v > 1.0 then
    return 1.0
  end
  return v
end

local function json_escape(s)
  s = tostring(s or "")
  s = string.gsub(s, "\\", "\\\\")
  s = string.gsub(s, "\"", "\\\"")
  s = string.gsub(s, "\n", "\\n")
  s = string.gsub(s, "\r", "\\r")
  return s
end

local function ensure_defaults()
  for k, v in pairs(defaults) do
    if PipBoyBridgeDB[k] == nil then
      PipBoyBridgeDB[k] = v
    end
  end
  PipBoyBridgeDB.rate = clamp_rate(tonumber(PipBoyBridgeDB.rate) or defaults.rate)
  PipBoyBridgeDB.overlay_rate = clamp_rate(tonumber(PipBoyBridgeDB.overlay_rate) or defaults.overlay_rate)
  PipBoyBridgeDB.bind_port = math.floor(tonumber(PipBoyBridgeDB.bind_port) or defaults.bind_port)
  if PipBoyBridgeDB.bind_port < 1024 or PipBoyBridgeDB.bind_port > 65535 then
    PipBoyBridgeDB.bind_port = defaults.bind_port
  end
  PipBoyBridgeDB.auto_bind = PipBoyBridgeDB.auto_bind and true or false
  PipBoyBridgeDB.bind_key = string.upper(tostring(PipBoyBridgeDB.bind_key or defaults.bind_key))
end

local function native_ok_value(ret)
  if ret == nil or ret == false then
    return false
  end
  if ret == 0 or ret == "0" then
    return false
  end
  return true
end

local function now_millis()
  return math.floor(GetTime() * 1000)
end

local function update_rotate_minimap()
  -- Vanilla 1.12 does not expose rotateMinimap CVar.
  if client_build <= 11200 then
    state.rotate_minimap = false
    return
  end

  if not GetCVar then
    state.rotate_minimap = false
    return
  end

  local ok, value = pcall(GetCVar, "rotateMinimap")
  if ok and value ~= nil and value ~= "" then
    state.rotate_minimap = (value ~= "0")
  else
    state.rotate_minimap = false
  end
end

local function resolve_minimap_arrow()
  if not Minimap or not Minimap.GetChildren then
    return nil
  end

  local children = { Minimap:GetChildren() }
  local guessed = children[9]

  for _, child in ipairs(children) do
    if child and child.IsObjectType and child:IsObjectType("Model") and not child:GetName() then
      local ok, model = pcall(child.GetModel, child)
      if ok and model and string.find(string.lower(model), "interface\\minimap\\minimaparrow") then
        guessed = child
        break
      end
    end
  end

  state.minimaparrow = guessed
  if state.minimaparrow and state.minimaparrow.SetFrameLevel then
    state.minimaparrow:SetFrameLevel(8)
  end
  return state.minimaparrow
end

local function normalize_angle(rad)
  if not rad then
    return nil
  end
  local two_pi = math.pi * 2
  while rad < 0 do
    rad = rad + two_pi
  end
  while rad >= two_pi do
    rad = rad - two_pi
  end
  return rad
end

local function facing_from_movement(x, y)
  if not x or not y then
    return nil
  end
  if state.last_x == nil or state.last_y == nil then
    state.last_x = x
    state.last_y = y
    return state.last_move_facing
  end

  local dx = x - state.last_x
  local dy = y - state.last_y
  state.last_x = x
  state.last_y = y

  if math.abs(dx) < 0.000001 and math.abs(dy) < 0.000001 then
    return state.last_move_facing
  end

  -- Map coordinates: x->right, y->down. Convert to 0°=up convention.
  local derived = normalize_angle(math.atan2(dx, -dy))
  state.last_move_facing = derived
  return derived
end

local function get_player_facing(x, y)
  local direct = nil
  local source = "none"
  if GetPlayerFacing then
    direct = GetPlayerFacing()
    if direct and math.abs(direct) > 0.000001 then
      direct = normalize_angle(direct)
      state.last_move_facing = direct
      return direct, "direct"
    end
  end

  if state.rotate_minimap and MiniMapCompassRing and MiniMapCompassRing.GetFacing then
    direct = (MiniMapCompassRing:GetFacing() * -1)
    if direct and math.abs(direct) > 0.000001 then
      direct = normalize_angle(direct)
      state.last_move_facing = direct
      return direct, "compass"
    end
  end

  local minimaparrow = state.minimaparrow
  if not minimaparrow or not minimaparrow.GetFacing then
    minimaparrow = resolve_minimap_arrow()
  end
  if minimaparrow and minimaparrow.GetFacing then
    direct = minimaparrow:GetFacing()
    if direct and math.abs(direct) > 0.000001 then
      direct = normalize_angle(direct)
      state.last_move_facing = direct
      return direct, "arrow"
    end
  end

  direct = normalize_angle(direct)
  local derived = facing_from_movement(x, y)

  if derived then
    source = "move"
    return derived, source
  end

  if direct then
    source = "direct_zero"
  end
  return direct, source
end

local base64_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local base64_index = {}
do
  for i = 1, string.len(base64_chars) do
    base64_index[string.sub(base64_chars, i, i)] = i - 1
  end
end

local function base64_decode(data)
  if not data or data == "" then
    return ""
  end
  local bytes = {}
  local quartet = {}
  local qn = 0
  local len = string.len(data)

  for i = 1, len do
    local ch = string.sub(data, i, i)
    if ch == "=" or base64_index[ch] ~= nil then
      qn = qn + 1
      quartet[qn] = ch
      if qn == 4 then
        local a = base64_index[quartet[1]] or 0
        local b = base64_index[quartet[2]] or 0
        local c = base64_index[quartet[3]] or 0
        local d = base64_index[quartet[4]] or 0
        local n = (a * 262144) + (b * 4096) + (c * 64) + d
        local b1 = math.mod(math.floor(n / 65536), 256)
        local b2 = math.mod(math.floor(n / 256), 256)
        local b3 = math.mod(n, 256)
        table.insert(bytes, string.char(b1))
        if quartet[3] ~= "=" then
          table.insert(bytes, string.char(b2))
        end
        if quartet[4] ~= "=" then
          table.insert(bytes, string.char(b3))
        end
        qn = 0
      end
    end
  end

  return table.concat(bytes)
end

local function parse_json_int(s, key)
  if not s or s == "" then
    return nil
  end
  local pattern = "\""..key.."\"%s*:%s*(-?%d+)"
  local value = string.match(s, pattern)
  if not value then
    return nil
  end
  return tonumber(value)
end

local function parse_json_string(s, key)
  if not s or s == "" then
    return nil
  end
  local pattern = "\""..key.."\"%s*:%s*\"([^\"]*)\""
  return string.match(s, pattern)
end

local function set_ime_focus(box, box_name)
  state.ime_focus = box and true or false
  state.ime_box = box
  state.ime_box_name = box_name or ""
end

local function hook_chat_editbox()
  if state.chat_hooked then
    return
  end
  if not ChatFrameEditBox then
    return
  end

  local box = ChatFrameEditBox
  local box_name = box:GetName() or "ChatFrameEditBox"
  local orig_on_focus_gained = box:GetScript("OnEditFocusGained")
  local orig_on_focus_lost = box:GetScript("OnEditFocusLost")

  box:SetScript("OnEditFocusGained", function()
    if orig_on_focus_gained then
      orig_on_focus_gained()
    end
    set_ime_focus(box, box_name)
  end)

  box:SetScript("OnEditFocusLost", function()
    if state.ime_box == box then
      set_ime_focus(nil, "")
    end
    if orig_on_focus_lost then
      orig_on_focus_lost()
    end
  end)

  state.chat_hooked = true
end

local function resolve_ime_target_box()
  if state.ime_box then
    return state.ime_box
  end
  if ChatFrameEditBox then
    if ChatFrameEditBox.Show and not ChatFrameEditBox:IsVisible() then
      ChatFrameEditBox:Show()
    end
    if ChatFrameEditBox.SetFocus then
      ChatFrameEditBox:SetFocus()
    end
    set_ime_focus(ChatFrameEditBox, ChatFrameEditBox:GetName() or "ChatFrameEditBox")
    return ChatFrameEditBox
  end
  return nil
end

local function insert_ime_text(text, submit)
  if not text or text == "" then
    return false
  end
  local box = resolve_ime_target_box()
  if not box then
    return false
  end

  if box.Insert then
    box:Insert(text)
  else
    local current = box:GetText() or ""
    box:SetText(current .. text)
    if box.SetCursorPosition then
      box:SetCursorPosition(string.len(current .. text))
    end
  end

  if submit then
    local handled = false
    local on_enter = box.GetScript and box:GetScript("OnEnterPressed") or nil
    if on_enter then
      local old_this = this
      local old_arg1 = arg1
      this = box
      arg1 = "ENTER"
      local ok = pcall(on_enter)
      this = old_this
      arg1 = old_arg1
      handled = ok
    end

    if not handled and box == ChatFrameEditBox and ChatEdit_SendText then
      ChatEdit_SendText(ChatFrameEditBox)
    end

    if box.ClearFocus then
      box:ClearFocus()
    end
  end

  return true
end

local function process_ime_import()
  local raw = nil

  if PipBoy_NativePollIme then
    local ok, ret = pcall(PipBoy_NativePollIme)
    if ok then
      raw = ret
    end
  end

  if not raw or raw == "" then
    return
  end

  local seq = parse_json_int(raw, "seq")
  if not seq or seq <= 0 or seq == state.last_ime_seq then
    return
  end
  state.last_ime_seq = seq

  local text_b64 = parse_json_string(raw, "text_b64")
  if not text_b64 or text_b64 == "" then
    return
  end
  local text = base64_decode(text_b64)
  if not text or text == "" then
    return
  end

  local submit = parse_json_int(raw, "submit")
  insert_ime_text(text, submit and submit ~= 0)
end

function PipBoy_UseQueuedItem()
  local bag = tonumber(PIPBOY_BAG)
  local slot = tonumber(PIPBOY_SLOT)
  if not bag or not slot then
    msg("queued item empty")
    return
  end
  if not UseContainerItem then
    msg("UseContainerItem unavailable")
    return
  end
  UseContainerItem(bag, slot, 1)
end

local function use_bag_item(bag, slot)
  if not bag or not slot then
    return false, "missing bag/slot"
  end
  if bag < 0 or bag > 11 then
    return false, "invalid bag"
  end
  if slot <= 0 or slot > 200 then
    return false, "invalid slot"
  end

  PIPBOY_BAG = bag
  PIPBOY_SLOT = slot

  if not PipBoy_NativeTriggerHotkey then
    return false, "PipBoy_NativeTriggerHotkey unavailable"
  end

  local ok_hotkey, ret_hotkey = pcall(PipBoy_NativeTriggerHotkey)
  if not ok_hotkey then
    return false, tostring(ret_hotkey or "PipBoy_NativeTriggerHotkey failed")
  end
  if ret_hotkey == nil or ret_hotkey == "0" or ret_hotkey == 0 or ret_hotkey == false then
    return false, "PipBoy_NativeTriggerHotkey returned nil/0"
  end
  return true, "PipBoy_NativeTriggerHotkey"
end

local function apply_auto_binding(force)
  local key
  local current
  local ok
  if not PipBoyBridgeDB.auto_bind then
    return false, "auto bind disabled"
  end
  if not SetBinding or not SaveBindings or not GetCurrentBindingSet then
    return false, "binding api unavailable"
  end

  key = string.upper(tostring(PipBoyBridgeDB.bind_key or ""))
  if key == "" then
    return false, "bind key empty"
  end

  if not force and GetBindingAction then
    current = GetBindingAction(key)
    if current == "PIPBOY_USE_QUEUED_ITEM" then
      return true, nil
    end
  end

  ok = SetBinding(key, "PIPBOY_USE_QUEUED_ITEM")
  if not ok then
    return false, "SetBinding failed"
  end
  SaveBindings(GetCurrentBindingSet())
  return true, nil
end

local function process_item_use_import()
  local raw = nil

  if PipBoy_NativePollItemUse then
    local ok, ret = pcall(PipBoy_NativePollItemUse)
    if ok then
      raw = ret
    end
  end

  if not raw or raw == "" then
    return
  end

  local seq = parse_json_int(raw, "seq")
  if not seq or seq <= 0 or seq == state.last_item_use_seq then
    return
  end
  state.last_item_use_seq = seq

  local bag = parse_json_int(raw, "bag")
  local slot = parse_json_int(raw, "slot")
  if not bag or not slot then
    return
  end

  local ok_use, src_or_err = use_bag_item(bag, slot)
  state.last_item_use_ok = ok_use and true or false
  if not ok_use then
    local now = GetTime()
    if (now - state.last_item_use_warn) > 1.5 then
      state.last_item_use_warn = now
      msg(string.format("item use failed bag=%d slot=%d reason=%s", bag, slot, tostring(src_or_err)))
    end
  end
end

local function build_overlay_payload()
  SetMapToCurrentZone()
  local map = GetMapInfo() or ""
  local zone = GetRealZoneText() or ""
  local count = 0
  local list = {}
  local hash_parts = {}

  if GetNumMapOverlays and GetMapOverlayInfo then
    local num = GetNumMapOverlays() or 0
    for i = 1, num do
      local tex, width, height, offsetX, offsetY = GetMapOverlayInfo(i)
      if tex and width and height and offsetX and offsetY then
        count = count + 1
        list[count] = string.format(
          "{\"tex\":\"%s\",\"x\":%d,\"y\":%d,\"w\":%d,\"h\":%d}",
          json_escape(tex),
          math.floor(offsetX),
          math.floor(offsetY),
          math.floor(width),
          math.floor(height)
        )
        hash_parts[count] = list[count]
      end
    end
  end

  local overlays_json = table.concat(list, ",")
  local hash = map .. "|" .. zone .. "|" .. tostring(count) .. "|" .. table.concat(hash_parts, ";")
  local payload = string.format(
    "{\"type\":\"map_overlay_sync\",\"ts\":%d,\"map\":\"%s\",\"zone\":\"%s\",\"count\":%d,\"overlays\":[%s]}",
    now_millis(),
    json_escape(map),
    json_escape(zone),
    count,
    overlays_json
  )

  return payload, hash, map, count
end

local function publish_overlay(force)
  if not PipBoyBridgeDB.enabled then
    return
  end

  local payload, hash, map, count = build_overlay_payload()
  if not payload then
    return
  end

  if state.overlay_retry_map ~= map then
    state.overlay_retry_map = map
    state.overlay_retry_elapsed = 0
  end

  if count and count == 0 and RequestMapOverlayInfo and state.overlay_retry_elapsed >= 5 then
    pcall(RequestMapOverlayInfo)
    state.overlay_retry_elapsed = 0
    force = true
  end

  local now_sec = GetTime()
  if (not force) and state.last_overlay_send_time > 0 and (now_sec - state.last_overlay_send_time) >= OVERLAY_HEARTBEAT_SEC then
    force = true
  end

  if (not force) and hash == state.last_overlay_hash and map == state.last_overlay_map then
    return
  end

  state.last_overlay_hash = hash
  state.last_overlay_map = map
  if PipBoy_PublishOverlay(payload) then
    state.last_overlay_send_time = now_sec
  end
end

local function normalize_percent_coord(v)
  v = tonumber(v)
  if not v then
    return nil
  end
  if v > 1 then
    v = v / 100
  end
  if v < 0 then v = 0 end
  if v > 1 then v = 1 end
  return v
end

local function texture_stem(tex)
  if not tex or tex == "" then
    return ""
  end
  local normalized = string.gsub(tostring(tex), "\\", "/")
  local stem = string.match(normalized, "([^/]+)$") or normalized
  stem = string.lower(stem)
  stem = string.gsub(stem, "%.[%w_]+$", "")
  return stem
end

local function quest_layer_from_icon(icon)
  if icon == "available" then return 1 end
  if icon == "available_c" then return 2 end
  if icon == "complete" then return 3 end
  if icon == "complete_c" then return 4 end
  if icon == "icon_vendor" then return 5 end
  if icon == "fav" then return 6 end
  if string.find(icon, "cluster_", 1, true) == 1 then return 9 end
  return 1
end

local function pick_best_quest_node(node_entries)
  local best = nil
  local best_icon = ""
  local best_layer = -1
  local best_has_texture = false

  for title, node in pairs(node_entries) do
    if type(node) == "table" then
      local icon = texture_stem(node.texture)
      local layer = tonumber(node.layer) or quest_layer_from_icon(icon)
      local has_texture = icon ~= ""
      if (not best)
        or layer > best_layer
        or (layer == best_layer and has_texture and not best_has_texture)
      then
        best = node
        best_icon = icon
        best_layer = layer
        best_has_texture = has_texture
        if not best.title or best.title == "" then
          best.title = title
        end
      end
    end
  end

  return best, best_icon, best_layer
end

local function should_filter_quest_marker(icon)
  if not QUEST_FILTER_GRAY_ICONS then
    return false
  end
  -- pfQuest uses _c variants for highlighted markers.
  -- `available` / `complete` are the gray variants shown as noisy points on companion map.
  if icon == "available" or icon == "complete" then
    return true
  end
  return false
end

local function build_quest_markers_payload()
  SetMapToCurrentZone()
  local map_name = GetMapInfo() or ""
  local zone_name = GetRealZoneText() or ""
  local map_id = 0
  local map_w = 0
  local map_h = 0
  local player_x = 0
  local player_y = 0
  local marker_count = 0
  local filtered_available = 0
  local filtered_complete = 0
  local markers = {}
  local hash_parts = {}

  local function resolve_map_id()
    local function safe_to_number(v)
      local t = type(v)
      if t == "number" then
        return v
      end
      if t == "string" then
        return tonumber(v)
      end
      return nil
    end

    local id = 0
    if pfMap and pfMap.GetMapID then
      local raw = pfMap:GetMapID()
      id = safe_to_number(raw) or 0
    end
    if id <= 0 and pfMap and pfMap.GetMapIDByName then
      local raw_zone = pfMap:GetMapIDByName(zone_name)
      id = safe_to_number(raw_zone) or 0
      if id <= 0 then
        local raw_map = pfMap:GetMapIDByName(map_name)
        id = safe_to_number(raw_map) or 0
      end
    end
    return id
  end

  local function resolve_minimap_size(id)
    if not id or id <= 0 then
      return nil, nil
    end
    local sizes = nil
    if pfMap and pfMap.minimap_sizes then
      sizes = pfMap.minimap_sizes[id] or pfMap.minimap_sizes[tostring(id)]
    end
    if (not sizes) and pfDB and pfDB["minimap"] then
      sizes = pfDB["minimap"][id] or pfDB["minimap"][tostring(id)]
    end
    if type(sizes) ~= "table" then
      return nil, nil
    end
    local w = tonumber(sizes[1]) or 0
    local h = tonumber(sizes[2]) or 0
    if w <= 0 or h <= 0 then
      return nil, nil
    end
    return w, h
  end

  map_id = resolve_map_id()
  local resolved_w, resolved_h = resolve_minimap_size(map_id)
  if resolved_w and resolved_h then
    map_w = resolved_w
    map_h = resolved_h
  end

  local px, py = GetPlayerMapPosition("player")
  player_x = normalize_percent_coord(px) or 0
  player_y = normalize_percent_coord(py) or 0

  local node_map = nil
  if map_id > 0 and pfMap and pfMap.nodes and pfMap.nodes["PFQUEST"] then
    node_map = pfMap.nodes["PFQUEST"][map_id]
  end

  if node_map then
    local stop = false
    for coords, node_entries in pairs(node_map) do
      if stop then break end
      if type(node_entries) == "table" then
        local node, icon, layer = pick_best_quest_node(node_entries)
        if node then
          local x = normalize_percent_coord(node.x)
          local y = normalize_percent_coord(node.y)
          if (not x or not y) and coords then
            local cx, cy = string.match(tostring(coords), "^(%-?[%d%.]+)|(%-?[%d%.]+)$")
            x = x or normalize_percent_coord(cx)
            y = y or normalize_percent_coord(cy)
          end

          if x and y then
            local title = tostring(node.title or node.quest or "")
            local qtype = tostring(node.QTYPE or "")
            local questid = tonumber(node.questid) or 0
            local cluster = node.cluster and 1 or 0
            if icon == "" then
              icon = cluster == 1 and "cluster_misc" or "available"
            end

            local skip_marker = should_filter_quest_marker(icon)
            if skip_marker then
              if icon == "available" then
                filtered_available = filtered_available + 1
              elseif icon == "complete" then
                filtered_complete = filtered_complete + 1
              end
              if marker_count >= QUEST_MARKER_MAX then
                stop = true
              end
            else
              marker_count = marker_count + 1
              markers[marker_count] = string.format(
                "{\"x\":%.6f,\"y\":%.6f,\"title\":\"%s\",\"questid\":%d,\"qtype\":\"%s\",\"icon\":\"%s\",\"layer\":%d,\"cluster\":%d}",
                x,
                y,
                json_escape(title),
                questid,
                json_escape(qtype),
                json_escape(icon),
                layer,
                cluster
              )
              hash_parts[marker_count] = string.format(
                "%.4f:%.4f:%s:%s:%d:%d",
                x,
                y,
                icon,
                qtype,
                questid,
                layer
              )
              if marker_count >= QUEST_MARKER_MAX then
                stop = true
              end
            end
          end
        end
      end
    end
  end

  local payload = string.format(
    "{\"type\":\"quest_markers_sync\",\"ts\":%d,\"map\":\"%s\",\"zone\":\"%s\",\"map_id\":%d,\"map_w\":%.3f,\"map_h\":%.3f,\"player_x\":%.6f,\"player_y\":%.6f,\"count\":%d,\"markers\":[%s]}",
    now_millis(),
    json_escape(map_name),
    json_escape(zone_name),
    map_id,
    map_w,
    map_h,
    player_x,
    player_y,
    marker_count,
    table.concat(markers, ",")
  )

  local hash = string.format(
    "%s|%s|%d|%d|%s",
    map_name,
    zone_name,
    map_id,
    marker_count,
    table.concat(hash_parts, ";")
  )

  return payload, hash, marker_count, filtered_available, filtered_complete
end

local function publish_quest_markers(force)
  if not PipBoyBridgeDB.enabled then
    return false
  end

  local payload, hash, marker_count, filtered_available, filtered_complete = build_quest_markers_payload()
  if not payload then
    return false
  end

  local now_sec = GetTime()
  if (not force) and state.last_quest_send_time > 0 and (now_sec - state.last_quest_send_time) >= QUEST_MARKER_HEARTBEAT_SEC then
    force = true
  end

  if (not force) and hash == state.last_quest_hash then
    return true
  end

  local ok = PipBoy_Publish(payload)
  state.last_quest_publish_ok = ok and true or false
  if ok then
    state.last_quest_hash = hash
    state.last_quest_send_time = now_sec
    state.last_quest_count = marker_count or 0
    state.last_quest_filtered_available = filtered_available or 0
    state.last_quest_filtered_complete = filtered_complete or 0
    state.quest_dirty = false
  else
    if (now_sec - state.last_quest_warn) > 5 then
      state.last_quest_warn = now_sec
      msg("quest marker publish failed; check native bridge and UDP bind")
    end
  end
  return ok and true or false
end

local function truncate_text(s, max_len)
  s = tostring(s or "")
  if string.len(s) <= max_len then
    return s
  end
  return string.sub(s, 1, max_len)
end

local function resolve_quest_id_by_qlog(qlogid)
  if not pfDatabase or not pfDatabase.GetQuestIDs then
    return 0
  end
  local ok, ids = pcall(pfDatabase.GetQuestIDs, pfDatabase, qlogid)
  if not ok or not ids then
    return 0
  end
  local raw = ids[1]
  local questid = tonumber(raw)
  return questid or 0
end

local function build_questlog_payload()
  local count = 0
  local entries = {}
  local hash_parts = {}
  local total = GetNumQuestLogEntries() or 0
  for qlogid = 1, total do
    if count >= QUEST_LOG_MAX then
      break
    end
    local title, level, tag, is_header, is_collapsed, is_complete = GetQuestLogTitle(qlogid)
    if title and not is_header then
      local questid = resolve_quest_id_by_qlog(qlogid)
      local watched = (IsQuestWatched and IsQuestWatched(qlogid)) and 1 or 0
      local complete = (is_complete == true or is_complete == 1) and 1 or 0
      local objectives = {}
      local obj_hash = {}
      local objectives_total = GetNumQuestLeaderBoards(qlogid) or 0
      local added_obj = 0
      for i = 1, objectives_total do
        if added_obj >= QUEST_LOG_OBJ_MAX then
          break
        end
        local obj_text, obj_type, obj_done = GetQuestLogLeaderBoard(i, qlogid)
        if obj_text and obj_text ~= "" then
          added_obj = added_obj + 1
          local done = obj_done and 1 or 0
          obj_text = truncate_text(obj_text, QUEST_LOG_TEXT_MAX)
          objectives[added_obj] = string.format(
            "{\"text\":\"%s\",\"done\":%d}",
            json_escape(obj_text),
            done
          )
          obj_hash[added_obj] = string.format("%d:%s", done, obj_text)
        end
      end

      count = count + 1
      entries[count] = string.format(
        "{\"questid\":%d,\"qlogid\":%d,\"title\":\"%s\",\"level\":%d,\"watched\":%d,\"complete\":%d,\"objectives\":[%s]}",
        questid,
        qlogid,
        json_escape(truncate_text(title, QUEST_LOG_TEXT_MAX)),
        tonumber(level) or 0,
        watched,
        complete,
        table.concat(objectives, ",")
      )
      hash_parts[count] = string.format(
        "%d:%d:%s:%d:%d:%s",
        questid,
        qlogid,
        title,
        watched,
        complete,
        table.concat(obj_hash, "|")
      )
    end
  end

  local payload = string.format(
    "{\"type\":\"quest_log_sync\",\"ts\":%d,\"count\":%d,\"entries\":[%s]}",
    now_millis(),
    count,
    table.concat(entries, ",")
  )
  local hash = table.concat(hash_parts, ";")
  return payload, hash, count
end

local function publish_questlog(force)
  if not PipBoyBridgeDB.enabled then
    return false
  end
  local payload, hash, count = build_questlog_payload()
  if not payload then
    return false
  end

  local now_sec = GetTime()
  if (not force) and state.last_questlog_send_time > 0 and (now_sec - state.last_questlog_send_time) >= QUEST_LOG_HEARTBEAT_SEC then
    force = true
  end

  if (not force) and hash == state.last_questlog_hash then
    return true
  end

  local ok = PipBoy_Publish(payload)
  state.last_questlog_publish_ok = ok and true or false
  if ok then
    state.last_questlog_hash = hash
    state.last_questlog_send_time = now_sec
    state.last_questlog_count = count or 0
    state.questlog_dirty = false
  else
    if (now_sec - state.last_questlog_warn) > 5 then
      state.last_questlog_warn = now_sec
      msg("quest log publish failed; check native bridge and UDP bind")
    end
  end
  return ok and true or false
end

local function item_id_from_link(link)
  if not link then
    return 0
  end
  local id = tonumber(string.match(link, "item:(%d+)"))
  return id or 0
end

local aux_info_module = nil
local aux_info_module_checked = false

local function get_aux_info_module()
  if aux_info_module_checked then
    return aux_info_module
  end
  aux_info_module_checked = true
  if not require then
    return nil
  end
  local ok, mod = pcall(require, "aux.util.info")
  if ok and type(mod) == "table" then
    aux_info_module = mod
  end
  return aux_info_module
end

local function apply_getiteminfo(out, query_arg)
  if not GetItemInfo or not query_arg then
    return
  end

  local gi_name, _, gi_quality, _, _, gi_class, gi_subclass, _, gi_equip_loc, _, gi_sell_price = GetItemInfo(query_arg)
  if not gi_name then
    return
  end

  if out.name == "" then
    out.name = gi_name or ""
  end
  if out.quality <= 0 then
    out.quality = tonumber(gi_quality) or 0
  end
  if out.class == "" then
    out.class = gi_class or ""
  end
  if out.subclass == "" then
    out.subclass = gi_subclass or ""
  end
  if out.equip_loc == "" and type(gi_equip_loc) == "string" and gi_equip_loc ~= "" then
    out.equip_loc = gi_equip_loc
  end
  if out.sell_price <= 0 then
    out.sell_price = tonumber(gi_sell_price) or 0
  end
end

local function apply_aux_info(out, item_id)
  if item_id <= 0 then
    return
  end
  local mod = get_aux_info_module()
  if not mod then
    return
  end

  if mod.item and (out.class == "" or out.subclass == "" or out.name == "" or out.quality <= 0 or out.equip_loc == "") then
    local ok_item, item = pcall(mod.item, item_id)
    if ok_item and type(item) == "table" then
      if out.name == "" then out.name = tostring(item.name or "") end
      if out.quality <= 0 then out.quality = tonumber(item.quality) or 0 end
      if out.class == "" then out.class = tostring(item.class or "") end
      if out.subclass == "" then out.subclass = tostring(item.subclass or "") end
      if out.equip_loc == "" then out.equip_loc = tostring(item.slot or "") end
    end
  end

  if out.sell_price <= 0 and mod.merchant_info then
    local ok_sell, sell_price = pcall(mod.merchant_info, item_id)
    if ok_sell then
      out.sell_price = tonumber(sell_price) or 0
    end
  end
end

local function apply_rdbitems_price(out, item_id)
  if out.sell_price > 0 or item_id <= 0 then
    return
  end
  if type(RDbItems) ~= "table" or type(RDbItems.item) ~= "table" then
    return
  end
  local entry = RDbItems.item[item_id]
  if type(entry) ~= "table" then
    return
  end
  out.sell_price = tonumber(entry[4]) or 0
  if out.name == "" then
    local locale_idx = (GetLocale and GetLocale() == "zhCN") and 2 or 1
    out.name = tostring(entry[locale_idx] or "")
  end
end

local function apply_sellvalues_price(out, item_id)
  if out.sell_price > 0 or item_id <= 0 then
    return
  end
  if type(SellValues) ~= "table" then
    return
  end
  out.sell_price = tonumber(SellValues[item_id]) or 0
end

local function resolve_item_meta(item_link, item_id)
  local out = {
    name = "",
    quality = 0,
    class = "",
    subclass = "",
    equip_loc = "",
    sell_price = 0,
  }

  apply_getiteminfo(out, item_link)
  if item_id > 0 then
    apply_getiteminfo(out, item_id)
  end
  apply_aux_info(out, item_id)
  apply_rdbitems_price(out, item_id)
  apply_sellvalues_price(out, item_id)

  if out.quality < 0 then out.quality = 0 end
  if out.sell_price < 0 then out.sell_price = 0 end
  return out
end

local EQUIP_SLOT_NAMES = {
  "HeadSlot",
  "NeckSlot",
  "ShoulderSlot",
  "ShirtSlot",
  "ChestSlot",
  "WaistSlot",
  "LegsSlot",
  "FeetSlot",
  "WristSlot",
  "HandsSlot",
  "Finger0Slot",
  "Finger1Slot",
  "Trinket0Slot",
  "Trinket1Slot",
  "BackSlot",
  "MainHandSlot",
  "SecondaryHandSlot",
  "RangedSlot",
  "TabardSlot",
  "AmmoSlot",
}

local tooltip_scan = nil
local tooltip_stats_cache = {}
local tooltip_stats_cache_count = 0
local TOOLTIP_STATS_CACHE_MAX = 256
local TOOLTIP_STATS_MAX_FIELDS = 10

local function ensure_tooltip_scan()
  if tooltip_scan then
    return tooltip_scan
  end
  if not CreateFrame then
    return nil
  end
  local ok, tip = pcall(CreateFrame, "GameTooltip", "PipBoyBridgeScanTooltip", nil, "GameTooltipTemplate")
  if ok and tip then
    tooltip_scan = tip
  end
  return tooltip_scan
end

local function ensure_tooltip_fontstrings(tip)
  if not tip or not tip.GetName then
    return
  end
  local tip_name = tip:GetName()
  if not tip_name or tip_name == "" then
    return
  end
  if _G[tip_name .. "TextLeft1"] then
    return
  end
  for i = 1, 32 do
    local left = tip:CreateFontString(tip_name .. "TextLeft" .. i, nil, "GameTooltipText")
    local right = tip:CreateFontString(tip_name .. "TextRight" .. i, nil, "GameTooltipText")
    tip:AddFontStrings(left, right)
  end
end

local function stat_tokens_from_globals()
  local tokens = {
    STR = { "Strength", "力量" },
    AGI = { "Agility", "敏捷" },
    STA = { "Stamina", "耐力" },
    INT = { "Intellect", "智力" },
    SPI = { "Spirit", "精神" },
    ARMOR = { "Armor", "护甲", "强化护甲" },
    AP = { "Attack Power", "攻击强度" },
    RANGEDAP = { "Ranged Attack Power", "远程攻击强度", "远程攻强" },
    SPELLDMG = { "Spell Damage", "Spell Power", "法术强度", "法术伤害" },
    HEAL = { "Healing", "治疗效果", "治疗法术" },
    HP = { "Health", "生命值", "生命" },
    MANA = { "Mana", "法力值", "法力" },
  }

  local global_map = {
    STR = ITEM_MOD_STRENGTH_SHORT,
    AGI = ITEM_MOD_AGILITY_SHORT,
    STA = ITEM_MOD_STAMINA_SHORT,
    INT = ITEM_MOD_INTELLECT_SHORT,
    SPI = ITEM_MOD_SPIRIT_SHORT,
    ARMOR = ITEM_MOD_ARMOR_SHORT or ARMOR,
    AP = ITEM_MOD_ATTACK_POWER_SHORT,
    RANGEDAP = ITEM_MOD_RANGED_ATTACK_POWER_SHORT,
    SPELLDMG = ITEM_MOD_SPELL_POWER_SHORT,
    HEAL = ITEM_MOD_SPELL_HEALING_DONE_SHORT,
    HP = ITEM_MOD_HEALTH_SHORT,
    MANA = ITEM_MOD_MANA_SHORT,
  }

  for key, val in pairs(global_map) do
    if type(val) == "string" and val ~= "" then
      local list = tokens[key] or {}
      local exists = false
      for _, t in ipairs(list) do
        if t == val then
          exists = true
          break
        end
      end
      if not exists then
        table.insert(list, 1, val)
      end
      tokens[key] = list
    end
  end
  return tokens
end

local STAT_TOKENS = stat_tokens_from_globals()

local function line_contains_token(line, line_lower, token)
  if type(token) ~= "string" or token == "" then
    return false
  end
  local token_lower = string.lower(token)
  if token_lower ~= token then
    return string.find(line, token, 1, true) ~= nil
  end
  return string.find(line_lower, token_lower, 1, true) ~= nil
end

local function parse_tooltip_stat_line(line, out)
  if type(line) ~= "string" or line == "" then
    return
  end
  local line_lower = string.lower(line)
  if string.find(line_lower, "durability", 1, true) or string.find(line, "耐久", 1, true) then
    return
  end

  local number = tonumber(string.match(line, "([%+%-]?%d+)"))
  if not number then
    return
  end
  if number >= 0 then
    number = math.floor(number + 0.5)
  else
    number = math.ceil(number - 0.5)
  end
  if number == 0 then
    return
  end

  for stat_key, token_list in pairs(STAT_TOKENS) do
    for _, token in ipairs(token_list) do
      if line_contains_token(line, line_lower, token) then
        out[stat_key] = (tonumber(out[stat_key]) or 0) + number
        return
      end
    end
  end
end

local function scan_item_stats_from_tooltip(query, slot_id)
  local tip = ensure_tooltip_scan()
  if not tip then
    return nil
  end
  ensure_tooltip_fontstrings(tip)

  local ok_set = pcall(function()
    tip:SetOwner(UIParent, "ANCHOR_NONE")
    tip:ClearLines()
    if slot_id and slot_id > 0 and tip.SetInventoryItem then
      tip:SetInventoryItem("player", slot_id)
    else
      tip:SetHyperlink(query)
    end
  end)
  if not ok_set then
    return nil
  end

  local out = {}
  local tip_name = tip:GetName()
  if not tip_name then
    return nil
  end
  local line_count = tonumber(tip:NumLines()) or 0
  if line_count < 2 then
    line_count = 32
  end
  for i = 2, line_count do
    local fs = _G[tip_name .. "TextLeft" .. i]
    if fs and fs.GetText then
      local text = fs:GetText()
      if text and text ~= "" then
        parse_tooltip_stat_line(text, out)
      end
    end
  end
  tip:Hide()

  if not next(out) then
    return nil
  end
  return out
end

local function scan_item_durability_from_tooltip(query, slot_id)
  local tip = ensure_tooltip_scan()
  if not tip then
    return nil, nil
  end
  ensure_tooltip_fontstrings(tip)

  local ok_set = pcall(function()
    tip:SetOwner(UIParent, "ANCHOR_NONE")
    tip:ClearLines()
    if slot_id and slot_id > 0 and tip.SetInventoryItem then
      tip:SetInventoryItem("player", slot_id)
    else
      tip:SetHyperlink(query)
    end
  end)
  if not ok_set then
    return nil, nil
  end

  local tip_name = tip:GetName()
  if not tip_name then
    return nil, nil
  end

  local cur, max = nil, nil
  local line_count = tonumber(tip:NumLines()) or 0
  if line_count < 2 then
    line_count = 32
  end
  for i = 2, line_count do
    local fs = _G[tip_name .. "TextLeft" .. i]
    if fs and fs.GetText then
      local text = fs:GetText()
      if text and text ~= "" then
        local a, b = string.match(text, "[Dd]urability[^%d]*(%d+)%s*/%s*(%d+)")
        if not a then
          a, b = string.match(text, "耐久[%s:：度]*(%d+)%s*/%s*(%d+)")
        end
        if a and b then
          cur = tonumber(a)
          max = tonumber(b)
          break
        end
      end
    end
  end
  tip:Hide()
  return cur, max
end

local function build_item_stats_payload(item_link, item_id, slot_id)
  local query = nil
  if type(item_link) == "string" and item_link ~= "" then
    query = item_link
  elseif item_id and item_id > 0 then
    query = "item:" .. tostring(item_id) .. ":0:0:0:0:0:0"
  end
  if not query then
    return "{}", ""
  end

  local function normalize_stat_key(key)
    key = string.upper(tostring(key or ""))
    if key == "" then return "" end
    if string.find(key, "ITEM_MOD_", 1, true) == 1 then
      return key
    end
    if key == "STR" then return "ITEM_MOD_STRENGTH_SHORT" end
    if key == "AGI" then return "ITEM_MOD_AGILITY_SHORT" end
    if key == "STA" then return "ITEM_MOD_STAMINA_SHORT" end
    if key == "INT" then return "ITEM_MOD_INTELLECT_SHORT" end
    if key == "SPI" then return "ITEM_MOD_SPIRIT_SHORT" end
    if key == "ARMOR" then return "ITEM_MOD_ARMOR_SHORT" end
    if key == "AP" then return "ITEM_MOD_ATTACK_POWER_SHORT" end
    if key == "RANGEDAP" then return "ITEM_MOD_RANGED_ATTACK_POWER_SHORT" end
    if key == "DMG" or key == "SPELLDMG" then return "ITEM_MOD_SPELL_POWER_SHORT" end
    if key == "HEAL" then return "ITEM_MOD_SPELL_HEALING_DONE_SHORT" end
    if key == "HP" then return "ITEM_MOD_HEALTH_SHORT" end
    if key == "MANA" then return "ITEM_MOD_MANA_SHORT" end
    return key
  end

  local cached = tooltip_stats_cache[query]
  if cached and cached.json and cached.hash then
    return cached.json, cached.hash
  end

  local merged = {}
  local function absorb_stats(raw_stats)
    if type(raw_stats) ~= "table" then
      return
    end
    for k, v in pairs(raw_stats) do
      local key = normalize_stat_key(k)
      if key ~= "" then
        local num = tonumber(v)
        if num then
          if num >= 0 then
            num = math.floor(num + 0.5)
          else
            num = math.ceil(num - 0.5)
          end
          if num ~= 0 then
            merged[key] = (tonumber(merged[key]) or 0) + num
          end
        end
      end
    end
  end

  local tt_stats = scan_item_stats_from_tooltip(query, slot_id)
  if tt_stats then
    absorb_stats(tt_stats)
  end

  local keys = {}
  local key_count = 0
  for key, num in pairs(merged) do
    num = tonumber(num)
    if key ~= "" and num and num ~= 0 then
      key_count = key_count + 1
      keys[key_count] = key
    end
  end
  if key_count == 0 then
    return "{}", ""
  end

  table.sort(keys)
  local json_parts = {}
  local hash_parts = {}
  local part_count = 0
  for _, key in ipairs(keys) do
    if part_count >= TOOLTIP_STATS_MAX_FIELDS then
      break
    end
    local num = tonumber(merged[key]) or 0
    if num ~= 0 then
      part_count = part_count + 1
      json_parts[part_count] = string.format("\"%s\":%d", json_escape(key), num)
      hash_parts[part_count] = string.format("%s=%d", key, num)
    end
  end

  if part_count == 0 then
    return "{}", ""
  end
  local json = "{" .. table.concat(json_parts, ",") .. "}"
  local hash = table.concat(hash_parts, ";")

  if not tooltip_stats_cache[query] then
    tooltip_stats_cache_count = tooltip_stats_cache_count + 1
  end
  tooltip_stats_cache[query] = { json = json, hash = hash }
  if tooltip_stats_cache_count > TOOLTIP_STATS_CACHE_MAX then
    tooltip_stats_cache = {}
    tooltip_stats_cache_count = 0
  end
  return json, hash
end

local function bcs_call(method)
  if type(BCS) ~= "table" then
    return nil
  end
  local fn = BCS[method]
  if type(fn) ~= "function" then
    return nil
  end
  local ok, a, b, c, d, e, f, g, h, i, j = pcall(fn, BCS)
  if not ok then
    return nil
  end
  return a, b, c, d, e, f, g, h, i, j
end

local function num(v)
  v = tonumber(v)
  if not v or v ~= v then
    return nil
  end
  return v
end

local function format_stat_value(v, kind)
  local n = num(v)
  if not n then
    return nil
  end
  if kind == "pct2" then
    return string.format("%.2f%%", n)
  end
  if kind == "pct1" then
    return string.format("%.1f%%", n)
  end
  if kind == "float1" then
    return string.format("%.1f", n)
  end
  if n >= 0 then
    return tostring(math.floor(n + 0.5))
  end
  return tostring(math.ceil(n - 0.5))
end

local function add_char_stat(rows, hash_parts, count, key, label, value, kind)
  local value_str = format_stat_value(value, kind)
  if not value_str then
    return count
  end
  count = count + 1
  rows[count] = string.format(
    "{\"k\":\"%s\",\"label\":\"%s\",\"v\":\"%s\"}",
    json_escape(key),
    json_escape(label),
    json_escape(value_str)
  )
  hash_parts[count] = string.format("%s=%s", key, value_str)
  return count
end

local function build_char_stats_payload()
  local rows = {}
  local hash_parts = {}
  local count = 0

  local _, str = UnitStat("player", 1)
  local _, agi = UnitStat("player", 2)
  local _, sta = UnitStat("player", 3)
  local _, intv = UnitStat("player", 4)
  local _, spi = UnitStat("player", 5)

  local _, effectiveArmor = UnitArmor("player")
  local ap_base, ap_pos, ap_neg = UnitAttackPower("player")
  local rap_base, rap_pos, rap_neg = UnitRangedAttackPower("player")

  local melee_hit = bcs_call("GetLiveHitRating")
  local ranged_hit = bcs_call("GetLiveRangedHitRating")
  local spell_hit, spell_hit_fire, spell_hit_frost, spell_hit_arcane, spell_hit_shadow, spell_hit_holy = bcs_call("GetLiveSpellHitRating")
  local melee_crit = bcs_call("GetLiveCritChance")
  local ranged_crit = bcs_call("GetLiveRangedCritChance")
  local spell_crit = bcs_call("GetLiveSpellCritChance")
  local spell_power, _, _, damage_power = bcs_call("GetLiveSpellPower")
  local heal_power = bcs_call("GetLiveHealingPower")
  local mana_base, mana_cast, mana_mp5 = bcs_call("GetLiveManaRegen")
  local haste_mul = bcs_call("GetLiveHaste")
  local gear_armor = bcs_call("GetLiveOnlyGearArmor")

  local ap = (num(ap_base) or 0) + (num(ap_pos) or 0) + (num(ap_neg) or 0)
  local rap = (num(rap_base) or 0) + (num(rap_pos) or 0) + (num(rap_neg) or 0)
  local haste_pct = nil
  if num(haste_mul) then
    haste_pct = (num(haste_mul) - 1) * 100
  end

  count = add_char_stat(rows, hash_parts, count, "str", "STR", str, "int")
  count = add_char_stat(rows, hash_parts, count, "agi", "AGI", agi, "int")
  count = add_char_stat(rows, hash_parts, count, "sta", "STA", sta, "int")
  count = add_char_stat(rows, hash_parts, count, "int", "INT", intv, "int")
  count = add_char_stat(rows, hash_parts, count, "spi", "SPI", spi, "int")
  count = add_char_stat(rows, hash_parts, count, "armor", "Armor", effectiveArmor, "int")
  count = add_char_stat(rows, hash_parts, count, "gear_armor", "Gear Armor", gear_armor, "int")
  count = add_char_stat(rows, hash_parts, count, "ap", "Attack Power", ap, "int")
  count = add_char_stat(rows, hash_parts, count, "rap", "Ranged AP", rap, "int")
  count = add_char_stat(rows, hash_parts, count, "melee_hit", "Melee Hit", melee_hit, "pct2")
  count = add_char_stat(rows, hash_parts, count, "ranged_hit", "Ranged Hit", ranged_hit, "pct2")
  count = add_char_stat(rows, hash_parts, count, "spell_hit", "Spell Hit", spell_hit, "pct2")
  count = add_char_stat(rows, hash_parts, count, "spell_hit_fire", "Fire Hit", spell_hit_fire, "pct2")
  count = add_char_stat(rows, hash_parts, count, "spell_hit_frost", "Frost Hit", spell_hit_frost, "pct2")
  count = add_char_stat(rows, hash_parts, count, "spell_hit_arcane", "Arcane Hit", spell_hit_arcane, "pct2")
  count = add_char_stat(rows, hash_parts, count, "spell_hit_shadow", "Shadow Hit", spell_hit_shadow, "pct2")
  count = add_char_stat(rows, hash_parts, count, "spell_hit_holy", "Holy Hit", spell_hit_holy, "pct2")
  count = add_char_stat(rows, hash_parts, count, "melee_crit", "Melee Crit", melee_crit, "pct2")
  count = add_char_stat(rows, hash_parts, count, "ranged_crit", "Ranged Crit", ranged_crit, "pct2")
  count = add_char_stat(rows, hash_parts, count, "spell_crit", "Spell Crit", spell_crit, "pct2")
  count = add_char_stat(rows, hash_parts, count, "spell_power", "Spell Power", spell_power, "int")
  count = add_char_stat(rows, hash_parts, count, "spell_damage", "Spell Damage", damage_power, "int")
  count = add_char_stat(rows, hash_parts, count, "heal_power", "Healing", heal_power, "int")
  count = add_char_stat(rows, hash_parts, count, "mana_regen", "Mana Regen", mana_base, "float1")
  count = add_char_stat(rows, hash_parts, count, "mana_cast", "Mana In Cast", mana_cast, "float1")
  count = add_char_stat(rows, hash_parts, count, "mana_mp5", "MP5", mana_mp5, "int")
  count = add_char_stat(rows, hash_parts, count, "haste", "Haste", haste_pct, "pct2")

  local payload = string.format(
    "{\"type\":\"char_stats_sync\",\"ts\":%d,\"count\":%d,\"rows\":[%s]}",
    now_millis(),
    count,
    table.concat(rows, ",")
  )
  local hash = table.concat(hash_parts, ";")
  return payload, hash, count
end

local function publish_char_stats(force)
  if not PipBoyBridgeDB.enabled then
    return false
  end

  local payload, hash, count = build_char_stats_payload()
  if not payload then
    return false
  end

  local now_sec = GetTime()
  if (not force) and hash == state.last_stats_hash and state.last_stats_send_time > 0 and (now_sec - state.last_stats_send_time) < STATS_HEARTBEAT_SEC then
    return true
  end

  local ok = PipBoy_Publish(payload)
  state.last_stats_publish_ok = ok and true or false
  if ok then
    state.last_stats_hash = hash
    state.last_stats_send_time = now_sec
    state.last_stats_count = count or 0
    state.stats_dirty = false
  else
    if (now_sec - state.last_stats_warn) > 5 then
      state.last_stats_warn = now_sec
      msg("char stats publish failed; check native bridge and UDP bind")
    end
  end
  return ok and true or false
end

local function build_equip_payload()
  local entries = {}
  local hash_parts = {}
  local count = 0
  local equipped_count = 0
  local yellow_count = 0
  local red_count = 0

  for _, slot_name in ipairs(EQUIP_SLOT_NAMES) do
    local slot_id = nil
    local empty_tex = ""
    if GetInventorySlotInfo then
      slot_id, empty_tex = GetInventorySlotInfo(slot_name)
    end
    if slot_id and slot_id >= 0 then
      local item_link = GetInventoryItemLink("player", slot_id)
      local item_id = item_id_from_link(item_link)
      local icon_tex = GetInventoryItemTexture and (GetInventoryItemTexture("player", slot_id) or "") or ""
      local meta = resolve_item_meta(item_link, item_id)
      local quality = tonumber(meta.quality) or 0
      if GetInventoryItemQuality then
        local q = GetInventoryItemQuality("player", slot_id)
        if q and q > 0 then
          quality = tonumber(q) or quality
        end
      end

      local has_icon = (icon_tex and icon_tex ~= "") and true or false
      local equipped = ((item_id > 0) or has_icon) and 1 or 0
      if equipped == 1 then
        equipped_count = equipped_count + 1
      end

      local durability_cur = -1
      local durability_max = -1
      local durability_pct = -1
      local warn = "none"
      if equipped == 1 then
        local cur, max = scan_item_durability_from_tooltip(item_link, slot_id)
        cur = tonumber(cur)
        max = tonumber(max)
        if cur and max and max > 0 then
          durability_cur = math.floor(cur)
          durability_max = math.floor(max)
          durability_pct = math.floor((durability_cur * 100 / durability_max) + 0.5)
          if durability_pct < 0 then durability_pct = 0 end
          if durability_pct > 100 then durability_pct = 100 end
          if durability_pct <= 20 then
            warn = "red"
            red_count = red_count + 1
          elseif durability_pct <= 50 then
            warn = "yellow"
            yellow_count = yellow_count + 1
          end
        end
      end

      local stats_json, stats_hash = build_item_stats_payload(item_link, item_id, slot_id)

      count = count + 1
      entries[count] = string.format(
        "{\"slot\":\"%s\",\"slot_id\":%d,\"equipped\":%d,\"item_id\":%d,\"empty_tex\":\"%s\",\"icon_tex\":\"%s\",\"link\":\"%s\",\"name\":\"%s\",\"quality\":%d,\"item_class\":\"%s\",\"item_subclass\":\"%s\",\"equip_loc\":\"%s\",\"durability_cur\":%d,\"durability_max\":%d,\"durability_pct\":%d,\"warn\":\"%s\",\"stats\":%s}",
        json_escape(slot_name),
        slot_id,
        equipped,
        item_id,
        json_escape(empty_tex or ""),
        json_escape(icon_tex),
        json_escape(item_link or ""),
        json_escape(meta.name or ""),
        quality,
        json_escape(meta.class or ""),
        json_escape(meta.subclass or ""),
        json_escape(meta.equip_loc or ""),
        durability_cur,
        durability_max,
        durability_pct,
        json_escape(warn),
        stats_json
      )

      hash_parts[count] = string.format(
        "%s:%d:%d:%s:%d:%d:%d:%s",
        slot_name,
        item_id,
        quality,
        tostring(item_link or ""),
        durability_cur,
        durability_max,
        durability_pct,
        stats_hash
      )
    end
  end

  local payload = string.format(
    "{\"type\":\"equip_sync\",\"ts\":%d,\"count\":%d,\"equipped_count\":%d,\"yellow_count\":%d,\"red_count\":%d,\"items\":[%s]}",
    now_millis(),
    count,
    equipped_count,
    yellow_count,
    red_count,
    table.concat(entries, ",")
  )
  local hash = table.concat(hash_parts, ";")
  return payload, hash, count, equipped_count, yellow_count, red_count
end

local function publish_equip(force)
  if not PipBoyBridgeDB.enabled then
    return false
  end

  local payload, hash, count, equipped_count, yellow_count, red_count = build_equip_payload()
  if not payload then
    return false
  end

  local now_sec = GetTime()
  if (not force) and hash == state.last_equip_hash and state.last_equip_send_time > 0 and (now_sec - state.last_equip_send_time) < EQUIP_HEARTBEAT_SEC then
    return true
  end

  local ok = PipBoy_Publish(payload)
  state.last_equip_publish_ok = ok and true or false
  if ok then
    state.last_equip_hash = hash
    state.last_equip_send_time = now_sec
    state.last_equip_count = count or 0
    state.last_equip_yellow = yellow_count or 0
    state.last_equip_red = red_count or 0
    state.equip_dirty = false
  else
    if (now_sec - state.last_equip_warn) > 5 then
      state.last_equip_warn = now_sec
      msg("equip publish failed; check PipBoyBridge.dll native bridge and UDP bind")
    end
  end
  return ok and true or false
end

local function build_bag_payload(rev)
  local items = {}
  local hash_parts = {}
  local item_count = 0

  for bag = 0, 4 do
    local bag_size = GetContainerNumSlots(bag)
    if bag_size and bag_size > 0 then
      for slot = 1, bag_size do
        local texture, stack_count = GetContainerItemInfo(bag, slot)
        local item_link = GetContainerItemLink(bag, slot)
        if item_link then
          local count = tonumber(stack_count) or 1
          if count < 1 then
            count = 1
          end
          local item_id = item_id_from_link(item_link)
          local icon_tex = texture or ""
          local meta = resolve_item_meta(item_link, item_id)
          local item_name = meta.name or ""
          local item_quality = tonumber(meta.quality) or 0
          local item_class = meta.class or ""
          local item_subclass = meta.subclass or ""
          local item_equip_loc = meta.equip_loc or ""
          local item_sell_price = tonumber(meta.sell_price) or 0

          item_count = item_count + 1
          items[item_count] = string.format(
            "{\"bag\":%d,\"slot\":%d,\"item_id\":%d,\"count\":%d,\"icon_tex\":\"%s\",\"link\":\"%s\",\"name\":\"%s\",\"quality\":%d,\"item_class\":\"%s\",\"item_subclass\":\"%s\",\"equip_loc\":\"%s\",\"sell_price\":%d}",
            bag,
            slot,
            item_id,
            count,
            json_escape(icon_tex),
            json_escape(item_link),
            json_escape(item_name),
            item_quality,
            json_escape(item_class),
            json_escape(item_subclass),
            json_escape(item_equip_loc),
            item_sell_price
          )

          hash_parts[item_count] = string.format(
            "%d:%d:%d:%d:%s",
            bag,
            slot,
            item_id,
            count,
            item_link
          )
        end
      end
    end
  end

  local payload = string.format(
    "{\"type\":\"bag_sync\",\"ts\":%d,\"rev\":%d,\"bank_known\":0,\"item_count\":%d,\"items\":[%s]}",
    now_millis(),
    rev or 1,
    item_count,
    table.concat(items, ",")
  )
  local hash = table.concat(hash_parts, ";")
  return payload, hash, item_count
end

local function publish_bag(force)
  if not PipBoyBridgeDB.enabled then
    return false
  end

  local next_rev = state.bag_rev + 1
  local payload, hash, item_count = build_bag_payload(next_rev)
  if not payload then
    return false
  end

  local now_sec = GetTime()
  if (not force) and hash == state.last_bag_hash and state.last_bag_send_time > 0 and (now_sec - state.last_bag_send_time) < BAG_HEARTBEAT_SEC then
    return true
  end

  local ok = PipBoy_Publish(payload)
  state.last_bag_publish_ok = ok and true or false

  if ok then
    state.bag_rev = next_rev
    state.last_bag_hash = hash
    state.last_bag_send_time = now_sec
    state.last_bag_item_count = item_count or 0
  else
    if (now_sec - state.last_bag_warn) > 5 then
      state.last_bag_warn = now_sec
      msg("bag publish failed; check PipBoyBridge.dll native bridge and UDP bind")
    end
  end
  return ok and true or false
end

function PipBoy_Init(bind_ip, bind_port)
  if bind_ip and bind_ip ~= "" then
    PipBoyBridgeDB.bind_ip = tostring(bind_ip)
  end
  if bind_port then
    local port = math.floor(tonumber(bind_port) or 0)
    if port >= 1024 and port <= 65535 then
      PipBoyBridgeDB.bind_port = port
    end
  end
  PipBoyBridgeDB.enabled = true
  state.initialized = true
  if not PipBoy_NativeInit then
    return false
  end
  local ok, ret = pcall(
    PipBoy_NativeInit,
    PipBoyBridgeDB.bind_ip,
    PipBoyBridgeDB.bind_port,
    1
  )
  if not ok then
    return false
  end
  return native_ok_value(ret)
end

function PipBoy_Publish(payload_json)
  if not PipBoyBridgeDB.enabled then
    return false
  end
  if not payload_json or payload_json == "" then
    return false
  end
  if not PipBoy_NativePublish then
    return false
  end
  local ok, ret = pcall(PipBoy_NativePublish, payload_json)
  if not ok then
    return false
  end
  return native_ok_value(ret)
end

function PipBoy_PublishOverlay(payload_json)
  if not PipBoyBridgeDB.enabled then
    return false
  end
  if not payload_json or payload_json == "" then
    return false
  end
  if not PipBoy_NativePublishOverlay then
    return false
  end
  local ok, ret = pcall(PipBoy_NativePublishOverlay, payload_json)
  if not ok then
    return false
  end
  return native_ok_value(ret)
end

function PipBoy_Shutdown()
  PipBoyBridgeDB.enabled = false
  if not PipBoy_NativeShutdown then
    return false
  end
  local ok, ret = pcall(PipBoy_NativeShutdown)
  if not ok then
    return false
  end
  return native_ok_value(ret)
end

local function build_payload()
  SetMapToCurrentZone()
  local x, y = GetPlayerMapPosition("player")
  if not x or not y then
    return nil
  end
  if x < 0 then x = 0 end
  if y < 0 then y = 0 end
  if x > 1 then x = 1 end
  if y > 1 then y = 1 end

  local zone = GetRealZoneText() or ""
  local map = GetMapInfo() or ""
  local player = UnitName("player") or ""
  local hp = UnitHealth("player") or 0
  local hp_max = UnitHealthMax("player") or 0
  local level = UnitLevel("player") or 0
  local ime_focus = state.ime_focus and 1 or 0
  local ime_box_name = state.ime_box_name or ""
  local facing, facing_src = get_player_facing(x, y)
  local facing_rad = "null"
  local facing_deg = "null"
  if facing then
    facing_rad = string.format("%.6f", facing)
    facing_deg = string.format("%.2f", facing * 57.29577951308232)
  end

  local payload = string.format(
    "{\"type\":\"pos\",\"ts\":%d,\"player\":\"%s\",\"map\":\"%s\",\"zone\":\"%s\",\"x\":%.6f,\"y\":%.6f,\"hp\":%d,\"hp_max\":%d,\"level\":%d,\"facing_rad\":%s,\"facing_deg\":%s,\"facing_src\":\"%s\",\"ime_focus\":%d,\"ime_box\":\"%s\"}",
    now_millis(),
    json_escape(player),
    json_escape(map),
    json_escape(zone),
    x,
    y,
    hp,
    hp_max,
    level,
    facing_rad,
    facing_deg,
    json_escape(facing_src or "none"),
    ime_focus,
    json_escape(ime_box_name)
  )
  return payload
end

local function report_status()
  msg(string.format(
    "enabled=%s rate=%.2fs overlay_rate=%.2fs bind=%s:%d autoBind=%s key=%s publishOK=%s bagOK=%s equipOK=%s statsOK=%s questOK=%s questLogOK=%s itemUseOK=%s bagItems=%d bagRev=%d equipCount=%d equipY=%d equipR=%d statsCount=%d questCount=%d questLogCount=%d qFiltAvail=%d qFiltComp=%d nativeInit=%s nativePub=%s nativeOv=%s nativeIme=%s nativeHotkey=%s nativePing=%s rotateMinimap=%s minimapArrow=%s imeFocus=%s imeBox=%s",
    tostring(PipBoyBridgeDB.enabled),
    PipBoyBridgeDB.rate,
    PipBoyBridgeDB.overlay_rate,
    PipBoyBridgeDB.bind_ip,
    PipBoyBridgeDB.bind_port,
    tostring(PipBoyBridgeDB.auto_bind),
    tostring(PipBoyBridgeDB.bind_key),
    tostring(state.last_publish_ok),
    tostring(state.last_bag_publish_ok),
    tostring(state.last_equip_publish_ok),
    tostring(state.last_stats_publish_ok),
    tostring(state.last_quest_publish_ok),
    tostring(state.last_questlog_publish_ok),
    tostring(state.last_item_use_ok),
    tonumber(state.last_bag_item_count) or 0,
    tonumber(state.bag_rev) or 0,
    tonumber(state.last_equip_count) or 0,
    tonumber(state.last_equip_yellow) or 0,
    tonumber(state.last_equip_red) or 0,
    tonumber(state.last_stats_count) or 0,
    tonumber(state.last_quest_count) or 0,
    tonumber(state.last_questlog_count) or 0,
    tonumber(state.last_quest_filtered_available) or 0,
    tonumber(state.last_quest_filtered_complete) or 0,
    tostring(PipBoy_NativeInit ~= nil),
    tostring(PipBoy_NativePublish ~= nil),
    tostring(PipBoy_NativePublishOverlay ~= nil),
    tostring(PipBoy_NativePollIme ~= nil),
    tostring(PipBoy_NativeTriggerHotkey ~= nil),
    tostring(PipBoy_NativePing ~= nil),
    tostring(state.rotate_minimap),
    tostring(state.minimaparrow ~= nil),
    tostring(state.ime_focus),
    tostring(state.ime_box_name or "")
  ))
end

local function on_update()
  if not PipBoyBridgeDB.enabled then
    return
  end
  hook_chat_editbox()
  process_ime_import()
  process_item_use_import()
  local payload = build_payload()
  if payload then
    local ok = PipBoy_Publish(payload)
    if not ok then
      local now = GetTime()
      if (now - state.last_publish_warn) > 5 then
        state.last_publish_warn = now
        msg("publish failed; check PipBoyBridge.dll native bridge and UDP bind")
      end
    end
    state.last_publish_ok = ok and true or false
  end
end

local function command_handler(input)
  local raw_input = tostring(input or "")
  local cmd, arg = string.match(raw_input, "^(%S+)%s*(.-)$")
  cmd = string.lower(tostring(cmd or ""))
  arg = arg or ""
  if not cmd or cmd == "" then
    report_status()
    return
  end

  if cmd == "on" then
    PipBoyBridgeDB.enabled = true
    PipBoy_Init(PipBoyBridgeDB.bind_ip, PipBoyBridgeDB.bind_port)
    msg("stream enabled")
    return
  end

  if cmd == "off" then
    PipBoy_Shutdown()
    msg("stream disabled")
    return
  end

  if cmd == "rate" then
    local rate = tonumber(arg)
    if not rate then
      msg("usage: /pipboy rate <seconds>")
      return
    end
    PipBoyBridgeDB.rate = clamp_rate(rate)
    msg(string.format("rate set to %.2fs", PipBoyBridgeDB.rate))
    return
  end

  if cmd == "bind" then
    local ip, port = string.match(arg or "", "^(%S+)%s+(%d+)$")
    if not ip or not port then
      msg("usage: /pipboy bind <ip> <port>")
      return
    end
    PipBoyBridgeDB.bind_ip = ip
    PipBoyBridgeDB.bind_port = math.floor(tonumber(port) or defaults.bind_port)
    PipBoy_Init(PipBoyBridgeDB.bind_ip, PipBoyBridgeDB.bind_port)
    msg("bind updated")
    return
  end

  if cmd == "status" then
    report_status()
    return
  end

  if cmd == "autobind" then
    local v = string.lower(tostring(arg or ""))
    if v == "on" then
      PipBoyBridgeDB.auto_bind = true
      local ok, err = apply_auto_binding(true)
      msg(string.format("autobind enabled ok=%s err=%s key=%s", tostring(ok), tostring(err), tostring(PipBoyBridgeDB.bind_key)))
      return
    end
    if v == "off" then
      PipBoyBridgeDB.auto_bind = false
      msg("autobind disabled")
      return
    end
    msg("usage: /pipboy autobind on|off")
    return
  end

  if cmd == "bindkey" then
    local key = string.upper(string.gsub(tostring(arg or ""), "^%s*(.-)%s*$", "%1"))
    if key == "" then
      msg("usage: /pipboy bindkey <KEY>")
      return
    end
    PipBoyBridgeDB.bind_key = key
    local ok, err = apply_auto_binding(true)
    msg(string.format("bindkey=%s ok=%s err=%s", key, tostring(ok), tostring(err)))
    return
  end

  if cmd == "bagsync" then
    state.bag_dirty = true
    state.bag_debounce_elapsed = BAG_DEBOUNCE_SEC
    local ok = publish_bag(true)
    msg(string.format("bag sync forced ok=%s", tostring(ok)))
    return
  end

  if cmd == "equipsync" then
    state.equip_dirty = true
    state.equip_elapsed = EQUIP_RATE_SEC
    local ok = publish_equip(true)
    msg(string.format("equip sync forced ok=%s count=%d y=%d r=%d", tostring(ok), tonumber(state.last_equip_count) or 0, tonumber(state.last_equip_yellow) or 0, tonumber(state.last_equip_red) or 0))
    return
  end

  if cmd == "statssync" then
    state.stats_dirty = true
    state.stats_elapsed = STATS_RATE_SEC
    local ok = publish_char_stats(true)
    msg(string.format("stats sync forced ok=%s count=%d", tostring(ok), tonumber(state.last_stats_count) or 0))
    return
  end

  if cmd == "questsync" then
    state.quest_dirty = true
    local ok = publish_quest_markers(true)
    msg(string.format("quest sync forced ok=%s count=%d", tostring(ok), tonumber(state.last_quest_count) or 0))
    return
  end

  if cmd == "questlogsync" then
    state.questlog_dirty = true
    local ok = publish_questlog(true)
    msg(string.format("questlog sync forced ok=%s count=%d", tostring(ok), tonumber(state.last_questlog_count) or 0))
    return
  end

  if cmd == "ping" then
    if not PipBoy_NativePing then
      msg("native ping unavailable (DLL not registered yet)")
      return
    end
    local ok, ret = pcall(PipBoy_NativePing)
    msg(string.format("native ping called ok=%s ret=%s", tostring(ok), tostring(ret)))
    return
  end

  if cmd == "bindstatus" then
    local key = tostring(PipBoyBridgeDB.bind_key or "F8")
    local action = ""
    if GetBindingAction then
      action = GetBindingAction(key) or ""
    end
    msg(string.format("%s action=%s queued=%s/%s", tostring(key), tostring(action), tostring(PIPBOY_BAG), tostring(PIPBOY_SLOT)))
    return
  end

  msg("commands: /pipboy on|off|rate <sec>|bind <ip> <port>|status|ping|bagsync|equipsync|statssync|questsync|questlogsync|bindstatus|autobind on|off|bindkey <KEY>")
end

frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
frame:RegisterEvent("BAG_UPDATE")
frame:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
frame:RegisterEvent("UPDATE_INVENTORY_DURABILITY")
frame:RegisterEvent("UNIT_INVENTORY_CHANGED")
frame:RegisterEvent("PLAYER_AURAS_CHANGED")
frame:RegisterEvent("UNIT_AURA")
frame:RegisterEvent("PLAYER_LEVEL_UP")
frame:RegisterEvent("PLAYER_DAMAGE_DONE_MODS")
frame:RegisterEvent("PLAYER_STATS_CHANGED")
frame:RegisterEvent("PLAYER_TALENT_UPDATE")
frame:RegisterEvent("QUEST_LOG_UPDATE")
frame:RegisterEvent("QUEST_WATCH_UPDATE")
frame:SetScript("OnEvent", function()
  local is_first_enter = (event == "PLAYER_ENTERING_WORLD" and not state.initialized)
  ensure_defaults()
  update_rotate_minimap()
  resolve_minimap_arrow()
  hook_chat_editbox()
  if is_first_enter then
    state.initialized = true
    state.bag_dirty = true
    state.equip_dirty = true
    state.stats_dirty = true
    state.quest_dirty = true
    state.questlog_dirty = true
    state.bag_debounce_elapsed = 0
    if PipBoyBridgeDB.auto_bind then
      local _, bind_err = apply_auto_binding(false)
      if bind_err then
        msg("autobind: " .. tostring(bind_err))
      end
    end
    local ok = PipBoy_Init(PipBoyBridgeDB.bind_ip, PipBoyBridgeDB.bind_port)
    if ok then
      msg("bridge initialized (native)")
    else
      msg("bridge backend unavailable")
    end
  end

  if state.initialized and PipBoyBridgeDB.enabled then
    if event == "BAG_UPDATE" then
      state.bag_dirty = true
      state.bag_debounce_elapsed = 0
    end
    if event == "PLAYER_EQUIPMENT_CHANGED" or event == "UPDATE_INVENTORY_DURABILITY" then
      state.equip_dirty = true
      state.equip_elapsed = EQUIP_RATE_SEC
      state.stats_dirty = true
      state.stats_elapsed = STATS_RATE_SEC
    end
    if event == "UNIT_INVENTORY_CHANGED" and tostring(arg1 or "") == "player" then
      state.equip_dirty = true
      state.equip_elapsed = EQUIP_RATE_SEC
      state.stats_dirty = true
      state.stats_elapsed = STATS_RATE_SEC
    end
    if event == "PLAYER_AURAS_CHANGED" or (event == "UNIT_AURA" and tostring(arg1 or "") == "player")
      or event == "PLAYER_LEVEL_UP" or event == "PLAYER_DAMAGE_DONE_MODS"
      or event == "PLAYER_STATS_CHANGED" or event == "PLAYER_TALENT_UPDATE" then
      state.stats_dirty = true
      state.stats_elapsed = STATS_RATE_SEC
    end
    if event == "QUEST_LOG_UPDATE" or event == "QUEST_WATCH_UPDATE" then
      state.quest_dirty = true
      state.questlog_dirty = true
      state.quest_elapsed = QUEST_MARKER_RATE_SEC
      state.questlog_elapsed = QUEST_LOG_RATE_SEC
    end
    if event == "PLAYER_ENTERING_WORLD" or event == "ZONE_CHANGED_NEW_AREA" then
      if event == "PLAYER_ENTERING_WORLD" or event == "ZONE_CHANGED_NEW_AREA" then
        state.overlay_retry_elapsed = 0
      end
      publish_overlay(true)
      state.equip_dirty = true
      state.stats_dirty = true
      state.quest_dirty = true
      state.questlog_dirty = true
      publish_equip(true)
      publish_char_stats(true)
      publish_quest_markers(true)
      publish_questlog(true)
    end
  end
end)

frame:SetScript("OnUpdate", function()
  if not state.initialized then
    return
  end
  state.elapsed = state.elapsed + arg1
  state.overlay_elapsed = state.overlay_elapsed + arg1
  state.overlay_retry_elapsed = state.overlay_retry_elapsed + arg1
  state.bag_debounce_elapsed = state.bag_debounce_elapsed + arg1
  state.equip_elapsed = state.equip_elapsed + arg1
  state.stats_elapsed = state.stats_elapsed + arg1
  state.quest_elapsed = state.quest_elapsed + arg1
  state.questlog_elapsed = state.questlog_elapsed + arg1

  if PipBoyBridgeDB.enabled then
    if state.bag_dirty then
      if state.bag_debounce_elapsed >= BAG_DEBOUNCE_SEC then
        if publish_bag(true) then
          state.bag_dirty = false
        end
        state.bag_debounce_elapsed = 0
      end
    else
      local now_sec = GetTime()
      if state.last_bag_send_time <= 0 or (now_sec - state.last_bag_send_time) >= BAG_HEARTBEAT_SEC then
        publish_bag(true)
      end
    end

    if state.equip_dirty or state.equip_elapsed >= EQUIP_RATE_SEC then
      publish_equip(state.equip_dirty)
      state.equip_elapsed = 0
    end
    if state.stats_dirty or state.stats_elapsed >= STATS_RATE_SEC then
      publish_char_stats(state.stats_dirty)
      state.stats_elapsed = 0
    end
  end

  if state.elapsed < PipBoyBridgeDB.rate then
    if state.quest_dirty or state.quest_elapsed >= QUEST_MARKER_RATE_SEC then
      publish_quest_markers(state.quest_dirty)
      state.quest_elapsed = 0
    end
    if state.questlog_dirty or state.questlog_elapsed >= QUEST_LOG_RATE_SEC then
      publish_questlog(state.questlog_dirty)
      state.questlog_elapsed = 0
    end
    if state.stats_dirty or state.stats_elapsed >= STATS_RATE_SEC then
      publish_char_stats(state.stats_dirty)
      state.stats_elapsed = 0
    end
    if state.overlay_elapsed >= PipBoyBridgeDB.overlay_rate then
      state.overlay_elapsed = 0
      publish_overlay(false)
    end
    return
  end
  state.elapsed = 0
  on_update()
  if state.quest_dirty or state.quest_elapsed >= QUEST_MARKER_RATE_SEC then
    publish_quest_markers(state.quest_dirty)
    state.quest_elapsed = 0
  end
  if state.questlog_dirty or state.questlog_elapsed >= QUEST_LOG_RATE_SEC then
    publish_questlog(state.questlog_dirty)
    state.questlog_elapsed = 0
  end
  if state.stats_dirty or state.stats_elapsed >= STATS_RATE_SEC then
    publish_char_stats(state.stats_dirty)
    state.stats_elapsed = 0
  end
  if state.overlay_elapsed >= PipBoyBridgeDB.overlay_rate then
    state.overlay_elapsed = 0
    publish_overlay(false)
  end
end)

SLASH_PIPBOYBRIDGE1 = "/pipboy"
SlashCmdList["PIPBOYBRIDGE"] = command_handler
