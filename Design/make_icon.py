# Writes Syncline's icon artwork as SVG: rock strata bent into a syncline (a fold that sags in the
# middle), split down the centre into two sides whose layers line up: two folders, kept in step.
# Run: python3 make_icon.py > syncline-icon.svg
W = 1024
SAG = 190          # how far the layers dip at the centre
SEAM = 30          # the gap between the two sides
layers = [  # (colour, thickness) from the top down
    ("#EFE8DA", 170),  # chalk
    ("#D9A976", 92),   # sandstone
    ("#C3842F", 46),   # ochre
    ("#EFE8DA", 26),   # chalk
    ("#4E5C67", 120),  # slate
    ("#D9A976", 58),   # sandstone
    ("#9E4E37", 40),   # ironstone
    ("#C3842F", 86),   # ochre
    ("#EFE8DA", 24),   # chalk
    ("#4E5C67", 200),  # slate
    ("#2F3A43", 400),  # deep slate
]
def boundary(y):
    return f"M -20 {y} Q {W/2} {y + 2*SAG} {W+20} {y}"
out = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {W}" width="{W}" height="{W}">',
       f'<rect width="{W}" height="{W}" fill="#252E36"/>']
y = -SAG - 30
paths = []
for colour, thickness in layers:
    top, bottom = y, y + thickness
    # The band between two parallel sagging curves.
    d = (f"M -20 {top} Q {W/2} {top + 2*SAG} {W+20} {top} "
         f"L {W+20} {bottom} Q {W/2} {bottom + 2*SAG} -20 {bottom} Z")
    paths.append(f'<path d="{d}" fill="{colour}"/>')
    y = bottom
out += paths
out.append(f'<rect x="{W/2 - SEAM/2}" y="-10" width="{SEAM}" height="{W+20}" fill="#252E36"/>')
out.append('</svg>')
print("\n".join(out))
