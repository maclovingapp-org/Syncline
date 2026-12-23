# Measures every text/control colour against every surface it can sit on (WCAG 2.x contrast ratio).
# Run: python3 contrast.py  (the table goes into docs/design-system.md)
def lum(h):
    h = h.lstrip('#'); r, g, b = (int(h[i:i+2], 16) / 255 for i in (0, 2, 4))
    f = lambda c: c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4
    return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b)
def ratio(a, b):
    la, lb = sorted((lum(a), lum(b)), reverse=True); return (la + 0.05) / (lb + 0.05)
modes = {
 "Light": dict(
   surfaces={"ground": "#F4EFE6", "sidebar": "#EAE3D6", "panel": "#FBF8F2", "field": "#FFFFFF", "selectedRow": "#E2D9C8"},
   text={"ink": "#1E252B", "ink2": "#465058", "ink3": "#525B63"},
   controls={"hairlineStrong": "#7D7464", "focus": "#8A5A1C", "primary": "#33414C", "switchOff": "#7D7465"},
   bands={"copy": ("#D9A976", "#1E252B"), "replace": ("#C3842F", "#1E252B"), "delete": ("#4E5C67", "#F6F1E7"),
          "move": ("#AFBAC2", "#1E252B"), "conflict": ("#9E4E37", "#F6F1E7"), "same": ("#DDD5C6", "#1E252B")},
   onPrimary="#F6F1E7"),
 "Dark": dict(
   surfaces={"ground": "#192026", "sidebar": "#20282F", "panel": "#252E36", "field": "#141A1F", "selectedRow": "#33404A"},
   text={"ink": "#EFE8DA", "ink2": "#C9C1B3", "ink3": "#B6AFA2"},
   controls={"hairlineStrong": "#8A96A0", "focus": "#E0A552", "primary": "#E3C9A0", "switchOff": "#8B969F"},
   bands={"copy": ("#C99A68", "#161C21"), "replace": ("#C3842F", "#161C21"), "delete": ("#7C8D99", "#11161A"),
          "move": ("#5E6E7A", "#F6F1E7"), "conflict": ("#C97558", "#161C21"), "same": ("#3A454E", "#EFE8DA")},
   onPrimary="#192026"),
}
for mode, m in modes.items():
    print(f"\n## {mode}")
    print("| colour | " + " | ".join(m["surfaces"]) + " |")
    print("|---|" + "---|" * len(m["surfaces"]))
    for name, c in {**m["text"], **m["controls"]}.items():
        row = [f"{ratio(c, s):.1f}" for s in m["surfaces"].values()]
        print(f"| {name} {c} | " + " | ".join(row) + " |")
    print("\n| band | fill vs ground | text on band |")
    print("|---|---|---|")
    for name, (fill, text) in m["bands"].items():
        print(f"| {name} {fill} | {ratio(fill, m['surfaces']['ground']):.1f} | {ratio(text, fill):.1f} |")
    print(f"\nonPrimary on primary: {ratio(m['onPrimary'], m['controls']['primary']):.1f}")
