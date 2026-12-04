#Requires AutoHotkey v2.0
#SingleInstance Force

; F10：开始 / 停止左键连点（默认每秒一次）。
; 连点期间鼠标位置一旦变化，立即自动停止。

; ===== 可调参数 =====
ClickInterval := 1000    ; 连点间隔（毫秒），1000 即每秒一次
MoveThreshold := 3       ; 鼠标位移超过该像素数即判定为“移动”
MoveCheckInterval := 20  ; 鼠标位移检测周期（毫秒）

; ===== 运行状态 =====
IsClicking := false
AnchorX := 0
AnchorY := 0

F10::ToggleClicking()

ToggleClicking() {
    global IsClicking
    if (IsClicking)
        StopClicking("已停止连点")
    else
        StartClicking()
}

StartClicking() {
    global IsClicking, AnchorX, AnchorY, ClickInterval, MoveCheckInterval
    MouseGetPos(&AnchorX, &AnchorY)
    IsClicking := true
    Click("Left")  ; 先立即点一次，之后按固定间隔重复
    SetTimer(DoClick, ClickInterval)
    SetTimer(WatchMouseMove, MoveCheckInterval)
    ShowTip("开始连点：F10 停止")
}

StopClicking(message) {
    global IsClicking
    IsClicking := false
    SetTimer(DoClick, 0)
    SetTimer(WatchMouseMove, 0)
    ShowTip(message)
}

DoClick() {
    global IsClicking
    if (!IsClicking)
        return
    Click("Left")
}

WatchMouseMove() {
    global IsClicking, AnchorX, AnchorY, MoveThreshold
    if (!IsClicking)
        return
    MouseGetPos(&x, &y)
    if (Abs(x - AnchorX) > MoveThreshold || Abs(y - AnchorY) > MoveThreshold)
        StopClicking("检测到鼠标移动，已停止连点")
}

ShowTip(message) {
    ToolTip(message, A_ScreenWidth // 2 - 120, 60)
    SetTimer(ClearTip, -800)
}

ClearTip() {
    ToolTip()
}
