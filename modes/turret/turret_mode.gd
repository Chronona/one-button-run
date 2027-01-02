extends "res://core/game_mode.gd"

# タレット防衛モード。タップ = 照準を 45 度時計回りに回す。
#
# 遊び方: 中央のタレットは常に正面へ自動射撃する。8 方向の外周から
# 敵が中心へ迫るので、タップで照準を回して迎撃する。敵がコアに
# 到達すると終わり。放置すると照準外の敵が必ず到達する。
#
# 時間も入力もホストから注入されるので、このスクリプトは自前の更新も
# 入力受け付けも持たない（tests/contract/test_input_isolation.gd が静的に検査）。

const CENTER := Vector2(576.0, 324.0)
const SECTOR_COUNT := 8
const SECTOR_STEP := TAU / 8.0
const ARENA_RADIUS := 300.0

const CORE_RADIUS := 46.0
const ENEMY_RADIUS := 15.0
const SPAWN_RADIUS := 620.0
const FAIL_RADIUS := CORE_RADIUS + ENEMY_RADIUS

const BASE_ENEMY_SPEED := 78.0
const SPEED_PER_SECOND := 1.1
const MAX_ENEMY_SPEED := 190.0

const FIRE_INTERVAL := 0.2
const TRACER_FADE := 0.12
const KILL_SCORE := 12.0
const INITIAL_SPAWN_COOLDOWN := 0.8
const BASE_SPAWN_INTERVAL := 1.3
const MIN_SPAWN_INTERVAL := 0.7
const SPAWN_SHRINK := 0.0065
const SPAWN_RANDOM := 0.18

const GUIDE_COLOR := Color(0.35, 0.5, 0.78, 0.2)
const GUIDE_AIM_COLOR := Color(0.45, 0.85, 1.0, 0.55)
const GUIDE_DANGER_COLOR := Color(1.0, 0.45, 0.5, 0.55)
const AIM_COLOR := Color(1.0, 0.82, 0.4, 1.0)
const AIM_READY_COLOR := Color(1.0, 0.45, 0.5, 1.0)
const CORE_GLOW_BASE_COLOR := Color(0.2, 0.5, 0.75, 0.18)
const CORE_GLOW_DANGER_COLOR := Color(1.0, 0.42, 0.52, 1.0)
const CORE_GLOW_PULSE_SPEED := 9.0

const ENEMY_COLORS := [
	Color(1.0, 0.42, 0.52, 1.0),
	Color(1.0, 0.62, 0.32, 1.0),
	Color(0.98, 0.86, 0.38, 1.0),
	Color(0.55, 0.9, 0.62, 1.0),
]
const CORE_COLORS := [
	Color(0.25, 0.92, 1.0, 1.0),
	Color(0.32, 0.84, 1.0, 1.0),
	Color(0.42, 0.74, 1.0, 1.0),
	Color(0.52, 0.66, 1.0, 1.0),
	Color(0.64, 0.6, 1.0, 1.0),
	Color(0.76, 0.58, 1.0, 1.0),
	Color(0.88, 0.6, 1.0, 1.0),
	Color(0.98, 0.64, 0.94, 1.0),
]

const FEEDBACK_MAP := {
	"act": {"particles": "RotateParticles", "se": "RotateSE"},
	"kill": {"particles": "HitParticles", "se": "HitSE"},
	"fail": {"particles": "CrashParticles", "se": "GameOverSE"},
	"record": {"particles": "", "se": "HighScoreSE"},
}

var enemy_speed: float = BASE_ENEMY_SPEED
var turret_sector: int = 0
var turret_angle: float = 0.0

var _elapsed: float = 0.0
var _failed: bool = false
var _spawn_cooldown: float = INITIAL_SPAWN_COOLDOWN
var _fire_cooldown: float = 0.0
var _enemies: Array[Dictionary] = []
var _last_kill_pos := CENTER
var _tracer_timer: float = 0.0
var _tracer_sector: int = 0
var _tracer_length: float = 220.0
var _guide_lines: Array[Line2D] = []
var _aim_locked: bool = false

@onready var turret: Polygon2D = $Turret
@onready var turret_core: Polygon2D = $TurretCore
@onready var arena_ring: Line2D = $ArenaRing
@onready var core_glow: Polygon2D = $CoreGlow
@onready var sector_guides: Node2D = $SectorGuides
@onready var tracer: Line2D = $Tracer
@onready var aim_label: Label = $AimLabel

func _ready() -> void:
	_build_ring(arena_ring, ARENA_RADIUS)
	_build_guides()
	_sync_visuals()
	_sync_tracer()

func get_feedback_map() -> Dictionary:
	return FEEDBACK_MAP

func get_difficulty() -> float:
	return enemy_speed

func is_failed() -> bool:
	return _failed

func get_feedback_position(event_name: String) -> Vector2:
	if event_name == "kill":
		return _last_kill_pos
	return CENTER

func get_player() -> Node:
	return self

# 一番中心に近い敵。ボットと警告表示が同じ並び順を見るための単一の入口。
func nearest_threat() -> Dictionary:
	var nearest: Dictionary = {}
	var nearest_radius := INF
	for enemy in _enemies:
		var radius := float(enemy["radius"])
		if radius < nearest_radius:
			nearest_radius = radius
			nearest = enemy
	return nearest

func has_enemy_in_sector(sector: int) -> bool:
	for enemy in _enemies:
		if int(enemy["sector"]) == sector:
			return true
	return false

func mode_start() -> void:
	_elapsed = 0.0
	_failed = false
	enemy_speed = BASE_ENEMY_SPEED
	turret_sector = 0
	turret_angle = 0.0
	_spawn_cooldown = INITIAL_SPAWN_COOLDOWN
	_fire_cooldown = 0.0
	_last_kill_pos = CENTER
	_tracer_timer = 0.0
	_tracer_sector = 0
	_tracer_length = 220.0
	_clear_enemies()
	_sync_visuals()
	_sync_tracer()

func mode_tick(delta: float, act_pressed: bool, _act_released: bool) -> void:
	_elapsed += delta
	enemy_speed = minf(BASE_ENEMY_SPEED + _elapsed * SPEED_PER_SECOND, MAX_ENEMY_SPEED)

	if act_pressed and not _failed:
		turret_sector = (turret_sector + 1) % SECTOR_COUNT
		turret_angle = SECTOR_STEP * float(turret_sector)
		host.emit_feedback("act")

	_fire_cooldown -= delta
	if _fire_cooldown <= 0.0:
		_fire()
		_fire_cooldown = FIRE_INTERVAL

	_advance_enemies(delta)

	_spawn_cooldown -= delta
	if _spawn_cooldown <= 0.0:
		_spawn_enemy()
		_spawn_cooldown = _current_spawn_interval() + host.get_rng().randf() * SPAWN_RANDOM

	_update_tracer(delta)
	_sync_visuals()

func _current_spawn_interval() -> float:
	return maxf(MIN_SPAWN_INTERVAL, BASE_SPAWN_INTERVAL - _elapsed * SPAWN_SHRINK)

func _direction(angle: float) -> Vector2:
	return Vector2(cos(angle), sin(angle))

func _spawn_enemy() -> void:
	# いま狙っている方向の真ん前には出さない。放置しても自動射撃で
	# 消え続けてしまうと「無操作で必ず死ぬ」契約が崩れるため。
	var offset: int = (host.get_rng().randi() % (SECTOR_COUNT - 1)) + 1
	var sector: int = (turret_sector + offset) % SECTOR_COUNT
	var angle := SECTOR_STEP * float(sector)

	var node := Polygon2D.new()
	node.polygon = PackedVector2Array([
		Vector2(0, -ENEMY_RADIUS),
		Vector2(ENEMY_RADIUS * 0.72, 0),
		Vector2(0, ENEMY_RADIUS),
		Vector2(-ENEMY_RADIUS * 0.72, 0),
	])
	node.color = ENEMY_COLORS[sector % ENEMY_COLORS.size()]
	node.position = CENTER + _direction(angle) * SPAWN_RADIUS
	node.rotation = angle
	add_child(node)

	_enemies.append({
		"node": node,
		"sector": sector,
		"radius": SPAWN_RADIUS,
		"angle": angle,
	})

func _advance_enemies(delta: float) -> void:
	if _failed:
		return
	for enemy in _enemies:
		var radius := float(enemy["radius"]) - enemy_speed * delta
		enemy["radius"] = radius
		if radius <= FAIL_RADIUS:
			_failed = true
			return
		var node: Polygon2D = enemy["node"]
		if is_instance_valid(node):
			var angle := float(enemy["angle"])
			node.position = CENTER + _direction(angle) * radius
			var approach := clampf((SPAWN_RADIUS - radius) / SPAWN_RADIUS, 0.0, 0.35)
			node.scale = Vector2.ONE * (1.0 + approach)

func _fire() -> void:
	if _failed:
		return

	var best_index := -1
	var best_radius := INF
	for i in _enemies.size():
		var enemy: Dictionary = _enemies[i]
		if int(enemy["sector"]) != turret_sector:
			continue
		var radius := float(enemy["radius"])
		if radius < best_radius:
			best_radius = radius
			best_index = i

	_tracer_sector = turret_sector
	_tracer_timer = TRACER_FADE
	_tracer_length = best_radius if best_index >= 0 else 220.0

	if best_index >= 0:
		var hit: Dictionary = _enemies[best_index]
		_enemies.remove_at(best_index)
		var angle := float(hit["angle"])
		_last_kill_pos = CENTER + _direction(angle) * best_radius
		_free_enemy_node(hit)
		host.add_score(KILL_SCORE)
		host.emit_feedback("kill")

	_sync_tracer()

func _clear_enemies() -> void:
	for enemy in _enemies:
		_free_enemy_node(enemy)
	_enemies.clear()

func _free_enemy_node(enemy: Dictionary) -> void:
	var node: Polygon2D = enemy["node"]
	if is_instance_valid(node):
		node.queue_free()

func _update_tracer(delta: float) -> void:
	if _tracer_timer > 0.0:
		_tracer_timer = maxf(0.0, _tracer_timer - delta)
	_sync_tracer()

func _sync_tracer() -> void:
	if tracer == null:
		return
	if _tracer_timer <= 0.0:
		tracer.visible = false
		return
	var angle := SECTOR_STEP * float(_tracer_sector)
	tracer.visible = true
	tracer.points = PackedVector2Array([
		CENTER,
		CENTER + _direction(angle) * _tracer_length,
	])
	tracer.modulate.a = _tracer_timer / TRACER_FADE

func _sync_visuals() -> void:
	if turret != null:
		turret.rotation = turret_angle
	if turret_core != null:
		turret_core.color = CORE_COLORS[turret_sector % CORE_COLORS.size()]
	if aim_label != null:
		var locked := has_enemy_in_sector(turret_sector)
		if locked != _aim_locked:
			_aim_locked = locked
			aim_label.add_theme_color_override("font_color", AIM_READY_COLOR if locked else AIM_COLOR)
		aim_label.text = "AIM  %d / %d%s" % [turret_sector + 1, SECTOR_COUNT, "  LOCK" if locked else ""]
	_sync_core_glow()
	_sync_guides()

# 最も近い敵がコアへ近づくほど、コアの光を赤く脈打たせる。
# 当たり判定や難易度には影響しない、視覚だけの警告。
func _sync_core_glow() -> void:
	if core_glow == null:
		return
	var danger := 0.0
	var threat := nearest_threat()
	if not threat.is_empty():
		var radius := float(threat["radius"])
		danger = clampf((SPAWN_RADIUS - radius) / (SPAWN_RADIUS - FAIL_RADIUS), 0.0, 1.0)
		danger *= danger
	var pulse: float = 0.5 + 0.5 * sin(_elapsed * CORE_GLOW_PULSE_SPEED)
	var glow_color := CORE_GLOW_BASE_COLOR.lerp(CORE_GLOW_DANGER_COLOR, danger)
	glow_color.a = CORE_GLOW_BASE_COLOR.a + (0.28 + 0.16 * pulse) * danger
	core_glow.color = glow_color

func _sync_guides() -> void:
	for i in _guide_lines.size():
		var guide := _guide_lines[i]
		if i == turret_sector:
			guide.default_color = GUIDE_AIM_COLOR
		elif has_enemy_in_sector(i):
			guide.default_color = GUIDE_DANGER_COLOR
		else:
			guide.default_color = GUIDE_COLOR

func _build_ring(line: Line2D, radius: float) -> void:
	if line == null:
		return
	var points := PackedVector2Array()
	for i in 73:
		var angle := TAU * float(i) / 72.0
		points.append(CENTER + _direction(angle) * radius)
	line.points = points

func _build_guides() -> void:
	if sector_guides == null:
		return
	_guide_lines.clear()
	for i in SECTOR_COUNT:
		var angle := SECTOR_STEP * float(i)
		var direction := _direction(angle)
		var guide := Line2D.new()
		guide.width = 2.0
		guide.default_color = GUIDE_COLOR
		guide.points = PackedVector2Array([
			CENTER + direction * (ARENA_RADIUS - 26.0),
			CENTER + direction * ARENA_RADIUS,
		])
		sector_guides.add_child(guide)
		_guide_lines.append(guide)
