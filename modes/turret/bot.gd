extends RefCounted

# タレット防衛モード用の参照プレイヤー。
# 「ボットが書けない = 人間にも理不尽である」という仮定のもと、
# このボットが規定秒数を生存できることをプレイアビリティの代理指標にしている。
#
# 方針: 中心にいちばん近い敵を狙い、照準がその方向に合うまでタップで回す。
# タレットは正面に自動射撃するので、向きが合えば次の射撃で敵が消える。
# 敵は全員同じ速さで中心へ向かうため、最短距離の敵は消えるまで入れ替わらない。

func decide(main: Node, harness: RefCounted) -> void:
	var mode: Node = main.get_active_mode()
	if mode.is_failed():
		harness.release()
		return

	var threat: Dictionary = mode.nearest_threat()
	if threat.is_empty():
		harness.release()
		return

	if int(threat["sector"]) == int(mode.turret_sector):
		harness.release()
	else:
		harness.press()
