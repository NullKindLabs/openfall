"""Cross-platform key chords for the fixed AgentKey set."""

from __future__ import annotations

from ..core.types import AgentKey

# X11 keysym names (used by XTest).
X11_CHORDS: dict[AgentKey, tuple[str, ...]] = {
    AgentKey.ENTER: ("Return",),
    AgentKey.ESCAPE: ("Escape",),
    AgentKey.TAB: ("Tab",),
    AgentKey.UP: ("Up",),
    AgentKey.DOWN: ("Down",),
    AgentKey.LEFT: ("Left",),
    AgentKey.RIGHT: ("Right",),
    AgentKey.NEW_TAB: ("Control_L", "t"),
    AgentKey.CLOSE_TAB: ("Control_L", "w"),
    AgentKey.FIND: ("Control_L", "f"),
    AgentKey.RELOAD: ("Control_L", "r"),
    AgentKey.BACK: ("Alt_L", "Left"),
    AgentKey.ADDRESS: ("Control_L", "l"),
    AgentKey.NEW: ("Control_L", "n"),
}

# Linux evdev key codes (used by the XDG RemoteDesktop portal).
EVDEV_PAGE_DOWN = 109
EVDEV_PAGE_UP = 104

EVDEV_CHORDS: dict[AgentKey, tuple[int, ...]] = {
    AgentKey.ENTER: (28,),
    AgentKey.ESCAPE: (1,),
    AgentKey.TAB: (15,),
    AgentKey.UP: (103,),
    AgentKey.DOWN: (108,),
    AgentKey.LEFT: (105,),
    AgentKey.RIGHT: (106,),
    AgentKey.NEW_TAB: (29, 20),   # LeftCtrl + T
    AgentKey.CLOSE_TAB: (29, 17), # LeftCtrl + W
    AgentKey.FIND: (29, 33),      # LeftCtrl + F
    AgentKey.RELOAD: (29, 19),    # LeftCtrl + R
    AgentKey.BACK: (56, 105),     # LeftAlt + Left
    AgentKey.ADDRESS: (29, 38),   # LeftCtrl + L
    AgentKey.NEW: (29, 49),       # LeftCtrl + N
}
