#!/usr/bin/env python3
"""Fetches the models room0 uses. They stay out of the repository for their size, not their licence:
people and movements are Microsoft Rocketbox (MIT), furniture, surfaces and the view are Poly Haven (CC0).
Plants and trees are Poly Haven's too; slim-plants.py thins them in Blender. The outdoor ground is drawn by
Terrain3D (MIT). Needs ImageMagick, to shrink and pack textures, and Blender. Safe to run again: it only fetches what is missing."""
import concurrent.futures as cf, hashlib, json, os, shutil, subprocess, sys, urllib.parse, urllib.request, zipfile

HERE = os.path.dirname(os.path.realpath(__file__))
ROCKETBOX = "https://raw.githubusercontent.com/microsoft/Microsoft-Rocketbox/master/"
TREE = "https://api.github.com/repos/microsoft/Microsoft-Rocketbox/git/trees/master?recursive=1"
PEOPLE = "Male_Adult_08 Male_Adult_04 Male_Adult_13 Male_Adult_15 Female_Adult_05 Female_Adult_06 Female_Adult_09 Business_Female_01".split()
MOVES = ["static/%s_idle_breathe_01", "static/%s_idle_look_around_01", "static/%s_sit_table_idle_neutral_01", "static/%s_sit_chair_idle_neutral_01",
         "static/%s_wave_01", "static/%s_gestic_talk_neutral_01", "static/%s_gestic_talk_relaxed_01", "static/%s_cheer_01", "static/%s_dancing_cool", "static/%s_gestic_laugh_loud", "static/%s_gestic_listen_accept_01",
         "xy/%s_walk_neutral_01", "xy/%s_run_neutral_01", "xyz/%s_sit_down_chair_01", "xyz/%s_sit_stand_up_chair_01"]
PROPS = """modern_arm_chair_01 sofa_02 mid_century_lounge_chair modern_coffee_table_01 potted_plant_01 potted_plant_02 potted_plant_04 desk_lamp_arm_01
 steel_frame_shelves_03 book_encyclopedia_set_01 wall_clock football hanging_picture_frame_01 modern_wooden_cabinet ceramic_vase_01
 wooden_picnic_table painted_wooden_bench rock_moss_set_01 rock_moss_set_02 boulder_01 coast_rocks_01 coast_rocks_05 namaqualand_boulder_04
 dead_tree_trunk dead_tree_trunk_02 tree_stump_01 tree_stump_02 stone_fire_pit wooden_lantern_01 wooden_crate_02 outdoor_table_chair_set_01
 dining_chair_02 round_wooden_table_01 vintage_electric_kettle brass_pot_01 wooden_cutting_board wooden_bowl_01 food_apple_01 bananas
 croissant jug_01 modern_ceiling_lamp_01 bar_chair_round_01 wine_bottles_01 brass_goblets modern_coffee_table_02 brass_candleholders
 ocean_buoy lifebuoy wooden_barrels_01 namaqualand_boulder_02 metal_jerrycan moon_rock_01 moon_rock_03 moon_rock_05""".split()
# name: how many of its leaves to keep. The ones that stay grow to fill the gaps
PLANTS = {"fir_sapling_medium": 0.3, "fir_sapling": 0.35, "tree_small_02": 0.15, "island_tree_01": 0.2, "jacaranda_tree": 0.22,
          "shrub_03": 1.0, "fern_02": 1.0, "dandelion_01": 1.0, "periwinkle_plant": 1.0, "wild_rooibos_bush": 0.6, "quiver_tree_02": 1.0}
GROUND = ["leafy_grass", "gravel_ground_01", "forest_leaves_02", "forrest_ground_01", "park_dirt", "sand_03", "damp_beach_sand_02", "rocky_terrain_02", "aerial_beach_01"]
SKIES = ["meadow_2", "umhlanga_sunrise", "rogland_clear_night", "belfast_sunset_puresky", "lonely_road_afternoon_puresky"]
TERRAIN = ("https://github.com/TokisanGames/Terrain3D/releases/download/v1.1.0-stable/Terrain3D_v1.1.0-stable.zip", "51b78bc758f5759cbc8eaaab14e5cf4e8661717e265fdd760f5abf945f15b243")
SURFACES = ["weathered_brown_planks", "oak_veneer_01", "white_plaster_02", "grey_plaster", "herringbone_parquet",
            "floor_tiles_06", "long_white_tiles", "mixed_brick_wall", "dark_wooden_planks", "metal_plate_02", "blue_metal_plate"]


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
    for s in SKIES:
        yield api(poly + s)["hdri"]["8k"]["hdr"]["url"], f"mat/{s}.hdr"
    for p in PLANTS:
        d = api(poly + p)
        g = d["gltf"]["1k"]["gltf"]
        yield g["url"], f".plants/{p}/{p}.gltf"
        for k, v in g["include"].items():
            yield v["url"], f".plants/{p}/{k}"
        for k in d:   # the models come without the cut-out of their leaves
            if k.lower().split("_")[-1] in ("alpha", "opacity"):
                yield d[k]["1k"]["png"]["url"], f".plants/{p}/textures/{p}_{k.lower().replace('opacity', 'alpha')}.png"
    for s in GROUND:
        d = api(poly + s)
        for k in ("Diffuse", "Displacement", "nor_gl", "Rough"):
            yield d[k]["2k"]["jpg"]["url"], f".ground/{s}_{k.lower()}.jpg"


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


def pack():
    """Terrain3D wants height beside colour and roughness beside the normal, in one picture each."""
    os.makedirs(f"{HERE}/ground", exist_ok=True)
    for s in GROUND:
        src = f"{HERE}/.ground/{s}_"
        for rgb, a, out in (("diffuse", "displacement", "color"), ("nor_gl", "rough", "normal")):
            final = f"{HERE}/ground/{s}_{out}.png"
            if not os.path.exists(final):
                subprocess.run(["magick", f"{src}{rgb}.jpg", "(", f"{src}{a}.jpg", "-colorspace", "Gray", ")", "-alpha", "off",
                                "-compose", "CopyOpacity", "-composite", "-define", "png:color-type=6", "-depth", "8", f"PNG:{final}.part"], check=True)
                os.rename(f"{final}.part", final)


def terrain():
    if os.path.exists(f"{HERE}/addons/terrain_3d/.whole"):
        return
    z = f"{HERE}/.tools/terrain.zip"
    subprocess.run(["curl", "-sfL", "-o", z, TERRAIN[0]], check=True)
    if hashlib.sha256(open(z, "rb").read()).hexdigest() != TERRAIN[1]:
        sys.exit("the Terrain3D download is not the one we know")
    with zipfile.ZipFile(z) as f:   # only what runs on a desktop; the editor part is not needed
        names = [n for n in f.namelist() if n.startswith("addons/terrain_3d/") and not any(w in n for w in (".android", ".ios", ".web", "/csharp/", "/extras/", "/src/", "/tools/", "/menu/", "/brushes/", "/utils/", "plugin.cfg"))]
        f.extractall(HERE, names)
    open(f"{HERE}/addons/terrain_3d/.whole", "w").close()
    os.remove(z)


def slim():
    blender = shutil.which("blender") or "/Applications/Blender.app/Contents/MacOS/Blender"
    for p, keep in PLANTS.items():
        src, out = f"{HERE}/.plants/{p}", f"{HERE}/plants/{p}"
        made = f"{keep} {hashlib.md5(open(f'{HERE}/slim-plants.py', 'rb').read()).hexdigest()}"
        if os.path.exists(f"{out}/made") and open(f"{out}/made").read() == made:
            continue
        if not os.path.exists(blender):
            sys.exit("room0 needs Blender to prepare its trees: brew install --cask blender")
        os.makedirs(out, exist_ok=True)
        for f in os.listdir(f"{src}/textures"):
            if not f.endswith("_diff_1k.jpg"):
                continue
            part = f[:-12]
            alpha, cut = f"{src}/textures/{part}_alpha.png", []
            if os.path.exists(alpha):   # behind the cut-out goes the leaves' own average, or they turn grey from afar
                cut = ["(", alpha, "-colorspace", "Gray", ")", "-alpha", "off", "-compose", "CopyOpacity", "-composite",
                       "(", "+clone", "(", "+clone", "-resize", "1x1!", "-alpha", "off", "-resize", "1024x1024!", ")", "+swap", "-compose", "Over", "-composite", ")",
                       "+swap", "-compose", "CopyOpacity", "-composite"]
            subprocess.run(["magick", f"{src}/textures/{f}", *cut, f"{out}/{part}_color.png"], check=True)
            shutil.copy(f"{src}/textures/{part}_nor_gl_1k.jpg", f"{out}/{part}_normal.jpg")
        subprocess.run([blender, "-b", "--factory-startup", "--python-exit-code", "1", "-P", f"{HERE}/slim-plants.py", "--", p, str(keep)],
                       check=True, stdout=subprocess.DEVNULL)
        open(f"{out}/made", "w").write(made)   # last: it says this plant is whole


if __name__ == "__main__":
    with cf.ThreadPoolExecutor(12) as pool:
        errors = [e for e in pool.map(fetch, list(jobs())) if e]
    print("\n".join(errors) or "room0 assets are complete")
    if errors:
        sys.exit(1)
    terrain()
    pack()
    slim()
