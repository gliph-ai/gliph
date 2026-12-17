#!/usr/bin/env python3
"""Fetches the models room0 uses. They stay out of the repository for their size, not their licence:
people and movements are Microsoft Rocketbox (MIT), furniture, surfaces and the view are Poly Haven (CC0).
Needs ImageMagick, to shrink the people's textures. Safe to run again: it only fetches what is missing."""
import concurrent.futures as cf, json, os, subprocess, sys, urllib.parse, urllib.request

HERE = os.path.dirname(os.path.realpath(__file__))
ROCKETBOX = "https://raw.githubusercontent.com/microsoft/Microsoft-Rocketbox/master/"
TREE = "https://api.github.com/repos/microsoft/Microsoft-Rocketbox/git/trees/master?recursive=1"
PEOPLE = "Male_Adult_08 Male_Adult_04 Male_Adult_13 Male_Adult_15 Female_Adult_05 Female_Adult_06 Female_Adult_09 Business_Female_01".split()
MOVES = ["static/%s_idle_breathe_01", "static/%s_idle_look_around_01", "static/%s_sit_table_idle_neutral_01", "static/%s_sit_chair_idle_neutral_01",
         "static/%s_wave_01", "static/%s_gestic_talk_neutral_01", "static/%s_gestic_talk_relaxed_01", "static/%s_cheer_01", "static/%s_dancing_cool",
         "xy/%s_walk_neutral_01", "xy/%s_run_neutral_01", "xyz/%s_sit_down_chair_01", "xyz/%s_sit_stand_up_chair_01"]
PROPS = """modern_arm_chair_01 sofa_02 mid_century_lounge_chair modern_coffee_table_01 potted_plant_01 potted_plant_02 potted_plant_04 desk_lamp_arm_01
 steel_frame_shelves_03 book_encyclopedia_set_01 wall_clock football hanging_picture_frame_01 modern_wooden_cabinet ceramic_vase_01""".split()
SURFACES = ["oak_veneer_01", "white_plaster_02", "grey_plaster", "herringbone_parquet"]


def api(url):
    return json.load(urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "room0-assets"}), timeout=40))


def jobs():
    for f in (x["path"] for x in api(TREE)["tree"] if x["type"] == "blob" and x["path"].startswith("Assets/Avatars/")):
        who, name = f.split("/")[3], os.path.basename(f)
        if who in PEOPLE and (name.endswith("_facial.fbx") or name.endswith(".tga")):
            yield ROCKETBOX + urllib.parse.quote(f), f"people/{who}/{name}"
    for g in "mf":
        for m in MOVES:
            m %= g
            yield f"{ROCKETBOX}Assets/Animations/all_animations_max_motextr_{m}.max.fbx", f"anim/{m.split('/')[1]}.fbx"
    poly = "https://api.polyhaven.com/files/"
    for p in PROPS:
        g = api(poly + p)["gltf"]["1k"]["gltf"]
        yield g["url"], f"props/{p}/{p}.gltf"
        for k, v in g["include"].items():
            yield v["url"], f"props/{p}/{k}"
    for s in SURFACES:
        d = api(poly + s)
        for k in ("Diffuse", "nor_gl", "arm"):
            if k in d:
                yield d[k]["2k"]["jpg"]["url"], f"mat/{s}_{k.lower()}.jpg"
    yield api(poly + "canary_wharf")["hdri"]["8k"]["hdr"]["url"], "mat/view.hdr"


def fetch(job):
    url, rel = job
    out = os.path.realpath(os.path.join(HERE, rel))
    if not out.startswith(HERE + os.sep):
        return f"refused path {rel}"
    # hair needs its transparency, the rest does not
    final = out if not out.endswith(".tga") else out[:-4] + (".png" if "opacity" in out else ".jpg")
    if os.path.exists(final):
        return None
    os.makedirs(os.path.dirname(out), exist_ok=True)
    part = out + ".part"
    if subprocess.run(["curl", "-sfL", "--retry", "3", "--max-time", "300", "-o", part, url]).returncode:
        return f"could not fetch {url}"
    if final == out:
        os.replace(part, out)
        return None
    bad = subprocess.run(["magick", "tga:" + part, "-resize", "1024x1024>", "-quality", "90", final]).returncode
    os.remove(part)
    return f"could not convert {rel}" if bad else None


if __name__ == "__main__":
    with cf.ThreadPoolExecutor(12) as pool:
        errors = [e for e in pool.map(fetch, list(jobs())) if e]
    print("\n".join(errors) or "room0 assets are complete")
    sys.exit(bool(errors))
