#!/usr/bin/env python3
"""Builds a demo home folder for the README pictures: five small projects, their Claude Code sessions, a few ideas
and their workflows. Run Kōbō on it with KOBO_HOME=<folder>, or let scripts/demo/demo.sh do it; nothing of the real
home is read.

readme-demo.py <folder> [--asking] [--long] [--empty]
--asking stops « Cartes hors ligne » earlier, where Claude is about to ask for a permission.
--long adds a project where every text is too long and many sessions sleep.
--empty makes a home without any session."""

import json
import os
import re
import shutil
import subprocess
import sys
import time
import uuid
from datetime import datetime, timedelta, timezone

arguments = [argument for argument in sys.argv[1:] if not argument.startswith("--")]
asking = "--asking" in sys.argv
long = "--long" in sys.argv
empty = "--empty" in sys.argv
home = os.path.abspath(arguments[0] if arguments else "build/readme-demo")
projects_root = os.path.join(home, "Projects")
claude_projects = os.path.join(home, ".claude", "projects")
app_support = os.path.join(home, "Library", "Application Support", "Kobo")
now = time.time()
MINUTE, HOUR, DAY = 60, 3600, 86400


def iso(at):
    return datetime.fromtimestamp(at, timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def at_hour(days_ago, hour, minute):
    """The age of a moment some days ago, at an hour of that day."""
    day = datetime.now() - timedelta(days=days_ago)
    return now - day.replace(hour=hour, minute=minute, second=0, microsecond=0).timestamp()


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as handle:
        handle.write(text)


def git(path, *command):
    subprocess.run(["git", "-C", path, "-c", "user.name=Demo", "-c", "user.email=demo@example.com",
                    "-c", "commit.gpgsign=false", *command], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def make_project(name, files):
    path = os.path.join(projects_root, name)
    os.makedirs(path, exist_ok=True)
    for relative, text in files.items():
        write(os.path.join(path, relative), text)
    git(path, "init", "-q", "-b", "main")
    git(path, "add", ".")
    git(path, "commit", "-q", "-m", "Premier jet")
    return path


def session(project, title, turns, age, working=None, branch="main", backups=()):
    """turns: ("user", text) / ("tools", [(name, input)]) / ("assistant", text) / ("next", recap, question, choices).
    working: the (name, input) of the tool in progress. backups: (path, version, file name or None, age)."""
    sid = str(uuid.uuid4())
    folder = os.path.join(claude_projects, re.sub(r"[^A-Za-z0-9]", "-", project))
    os.makedirs(folder, exist_ok=True)
    lines = []
    at = now - age - 20 * len(turns)
    base = {"sessionId": sid, "cwd": project, "entrypoint": "cli", "gitBranch": branch}

    def assistant(content, stop, at):
        lines.append({**base, "type": "assistant", "timestamp": iso(at), "uuid": str(uuid.uuid4()),
                      "message": {"role": "assistant", "model": "claude-opus-5-5", "content": content, "stop_reason": stop}})

    for path, version, name, backup_age in backups:
        lines.append({"type": "file-history-snapshot", "messageId": str(uuid.uuid4()), "snapshot": {"trackedFileBackups": {
            os.path.relpath(path, project): {"version": version, "backupFileName": name, "backupTime": iso(now - backup_age),
                                             "realParentDir": os.path.dirname(path)}}}})
    for turn in turns:
        at += 18
        kind = turn[0]
        if kind == "user":
            lines.append({**base, "type": "user", "timestamp": iso(at), "uuid": str(uuid.uuid4()),
                          "message": {"role": "user", "content": turn[1]}})
        elif kind == "tools":
            content = [{"type": "tool_use", "id": f"toolu_{uuid.uuid4().hex[:12]}", "name": name, "input": data}
                       for name, data in turn[1]]
            assistant(content, "tool_use", at)
            for block in content:
                lines.append({**base, "type": "user", "timestamp": iso(at + 2), "uuid": str(uuid.uuid4()),
                              "message": {"role": "user", "content": [
                                  {"type": "tool_result", "tool_use_id": block["id"], "content": "ok"}]}})
        elif kind == "assistant":
            assistant([{"type": "text", "text": turn[1]}], "end_turn", at)
        elif kind == "next":
            assistant([{"type": "tool_use", "id": f"toolu_{uuid.uuid4().hex[:12]}",
                        "name": "mcp__kobo__propose_next_step",
                        "input": {"recap": turn[1], "question": turn[2], "choices": turn[3]}}], "tool_use", at)
    if working:
        assistant([{"type": "tool_use", "id": "toolu_working", "name": working[0], "input": working[1]}], "tool_use", now - age)
    lines.append({"type": "custom-title", "customTitle": title, "sessionId": sid})
    file = os.path.join(folder, f"{sid}.jsonl")
    write(file, "\n".join(json.dumps(line, ensure_ascii=False, separators=(",", ":")) for line in lines) + "\n")
    os.utime(file, (now - age, now - age))
    return sid


def workflow(project, name, steps, failure):
    """Rows of four blocks, each read from left to right."""
    blocks = [{"id": str(uuid.uuid4()).upper(), "kind": kind, "title": title, "detail": detail,
               "x": index % 4 * 216, "y": index // 4 * 200, "isDisabled": False}
              for index, (kind, title, detail) in enumerate(steps)]
    links = [{"from": first["id"], "to": second["id"], "onFailure": False, "retries": 3}
             for first, second in zip(blocks, blocks[1:])]
    links.append({"from": blocks[failure[0]]["id"], "to": blocks[failure[1]]["id"], "onFailure": True, "retries": 3})
    write(os.path.join(project, "workflow.json"),
          json.dumps({"name": name, "blocks": blocks, "links": links}, ensure_ascii=False, indent=2))


def trail_page(button):
    """The screen Claude drew for « Cartes hors ligne »; its second version has the download button."""
    offline = """
    <div class="row"><div><strong>Carte hors ligne</strong><span>80 Mo, jusqu'à 30 km autour du tracé</span></div>
    <button>Télécharger la zone</button></div><hr>""" if button else ""
    return f"""<!doctype html>
<html lang="fr"><meta charset="utf-8"><title>Fiche rando</title>
<style>
body {{ margin: 0; padding: 28px 36px; font: 15px/22px -apple-system, sans-serif; color: #1B1D1A; background: #fff }}
h1 {{ margin: 0; font: 700 28px/34px -apple-system, sans-serif; letter-spacing: -0.01em }}
.quiet, .row span, dt {{ color: #5B6158 }}
.quiet {{ margin-top: 4px; line-height: 20px }}
svg {{ display: block; width: 100%; height: 300px; margin: 20px 0; border-radius: 16px }}
.row {{ display: flex; align-items: center; justify-content: space-between; gap: 20px }}
.row div {{ display: flex; flex-direction: column; gap: 2px }}
.row strong {{ font: 600 17px/22px -apple-system, sans-serif }}
.row span {{ font-size: 14px; line-height: 19px }}
button {{ height: 44px; padding: 0 22px; border: 0; border-radius: 22px; background: #1F6FD6; color: #fff; font: 600 15px -apple-system, sans-serif; white-space: nowrap }}
hr {{ margin: 20px 0 16px; border: 0; height: 1px; background: #E3E6E0 }}
dl {{ display: grid; grid-template-columns: repeat(3, 1fr); gap: 0 16px; margin: 0 }}
dt {{ grid-row: 1; font: 13px/18px -apple-system, sans-serif }} dd {{ margin: 2px 0 0; font: 600 17px/22px -apple-system, sans-serif }}
p {{ margin: 18px 0 0; color: #3A3F38 }}
</style>
<h1>Lac du Vallon par la crête</h1>
<div class="quiet">Boucle de 9,4 km, 640 m de dénivelé</div>
<svg viewBox="0 0 552 300" preserveAspectRatio="xMidYMid slice" fill="none" role="img" aria-label="Carte avec le tracé de la rando">
<rect width="552" height="300" fill="#E4EBDD"/>
<path d="M0 214C70 188 120 236 196 214S330 150 408 176s104 8 144-14V300H0Z" fill="#D3DFC8"/>
<path d="M372 0c-10 46 30 64 22 104s-52 44-50 86 40 56 34 110" stroke="#A9CBE0" stroke-width="12"/>
<g stroke="#BFCBB3" stroke-width="1.500"><path d="M40 92c30-46 104-52 132-12s-14 82-62 80S20 124 40 92z"/><path d="M62 98c18-28 70-32 88-6s-10 50-42 48-58-20-46-42z"/><path d="M84 104c10-14 36-16 46-2s-6 24-22 22-30-8-24-20z"/><path d="M440 40c30-20 76-10 82 22s-26 52-60 44-48-48-22-66z"/><path d="M456 54c16-10 42-6 46 12s-14 28-32 24-28-26-14-36z"/></g>
<path d="M66 252C110 232 120 190 164 178s70 24 112 0 40-74 88-88 72 6 108-22" stroke="#FFFFFF" stroke-width="8" stroke-linecap="round" stroke-linejoin="round"/>
<path d="M66 252C110 232 120 190 164 178s70 24 112 0 40-74 88-88 72 6 108-22" stroke="#1F6FD6" stroke-width="4" stroke-linecap="round" stroke-linejoin="round"/>
<circle cx="66" cy="252" r="7" fill="#FFFFFF" stroke="#1F6FD6" stroke-width="4"/><circle cx="472" cy="68" r="7" fill="#1F6FD6" stroke="#FFFFFF" stroke-width="3"/>
</svg>{offline}
<dl><dt>Durée</dt><dd>4 h 10</dd><dt>Point haut</dt><dd>2 352 m</dd><dt>Difficulté</dt><dd>Moyenne</dd></dl>
<p>Le sentier monte en forêt, puis suit la crête jusqu'au lac.</p>
</html>
"""


# The folder is only ever a demo home: start again from nothing, but never empty another folder.
if os.path.isdir(home) and os.listdir(home):
    if not os.path.exists(os.path.join(home, "demo.json")):
        sys.exit(f"{home} n'est pas un dossier de démonstration, je n'y touche pas.")
    shutil.rmtree(home)

if empty:
    write(os.path.join(home, "demo.json"), json.dumps({"positions": {}, "atlas": "", "harbor": "", "empty": "", "session": "", "isAsking": False}))
    sys.exit()

atlas = make_project("Atlas", {
    ".gitignore": ".env\n.build/\n",
    "README.md": "# Atlas\nCarnet de randonnée pour iPhone.\n",
    "CLAUDE.md": "# Règles\n\n- SwiftUI uniquement, pas de paquet externe\n- Les cartes doivent marcher hors ligne\n- Lancer `swift test` avant de finir un tour\n",
    "Sources/AtlasApp.swift": "import SwiftUI\n",
    "Sources/MapView.swift": "import MapKit\nimport SwiftUI\n\nstruct MapView: View {\n    let trail: Trail\n}\n",
})
pebble = make_project("Pebble", {"README.md": "# Pebble\nMinuteur Pomodoro dans la barre des menus.\n"})
lumen = make_project("Lumen", {"README.md": "# Lumen\nPortfolio photo statique.\n", "index.html": "<!doctype html>\n"})
harbor = make_project("Harbor", {"README.md": "# Harbor\nPetit outil en ligne de commande pour ranger ses téléchargements.\n"})
echo = make_project("Echo", {"README.md": "# Echo\nEnregistreur vocal qui transcrit.\n"})

# « Cartes hors ligne » works in a copy of its own, with a screen to look at in two versions.
offline_path = atlas
backups = []
if not asking:
    offline_path = os.path.join(atlas, ".claude", "worktrees", "cartes-hors-ligne")
    git(atlas, "worktree", "add", "-q", "-b", "worktree-cartes-hors-ligne", offline_path)
    page = os.path.join(offline_path, "maquettes", "fiche-rando.html")
    write(os.path.join(offline_path, "Sources", "TileCache.swift"), "import Foundation\n\nactor TileCache {\n    let limit = 80_000_000\n}\n")
    write(os.path.join(offline_path, "Sources", "MapView.swift"), "import MapKit\nimport SwiftUI\n\nstruct MapView: View {\n    let trail: Trail\n    let cache: TileCache\n}\n")
    write(page, trail_page(button=True))
    # Left out by Git, and gone with the copy when it is removed.
    write(os.path.join(offline_path, ".env"), "CLE_CARTES=demo\n")
    os.utime(page, (now - 6 * MINUTE, now - 6 * MINUTE))
    backups = [(page, 1, None, 9 * MINUTE), (page, 2, "fiche-rando@v2", 7 * MINUTE)]

turns = [
    ("user", "Regarde comment la carte charge ses tuiles aujourd'hui."),
    ("tools", [("Read", {"file_path": os.path.join(offline_path, "Sources/MapView.swift")})]),
    ("assistant", "MapView demande chaque tuile au serveur au moment de l'afficher. Rien n'est gardé sur l'appareil : en mode avion, la carte reste grise."),
    ("user", "Les cartes doivent marcher sans réseau pendant une rando. Tu peux t'en occuper ?"),
    ("tools", [("Grep", {"pattern": "MKTileOverlay"})]),
    ("assistant", "Je télécharge les tuiles de la zone choisie avant le départ et je les garde en cache sur l'appareil."),
]
if asking:
    turns += [
        ("tools", [("Write", {"file_path": os.path.join(offline_path, "Sources/TileCache.swift")}),
                   ("Edit", {"file_path": os.path.join(offline_path, "Sources/MapView.swift")})]),
        ("assistant", "Le cache est branché sur la carte. Je vérifie que rien n'est cassé avant de continuer."),
    ]
else:
    turns += [
        ("tools", [("Write", {"file_path": os.path.join(offline_path, "Sources/TileCache.swift")}),
                   ("Write", {"file_path": page}),
                   ("Edit", {"file_path": os.path.join(offline_path, "Sources/MapView.swift")}),
                   ("Bash", {"command": "swift test", "description": "Lance les tests"})]),
        ("assistant", "C'est en place : un bouton **Télécharger la zone** dans la fiche d'une rando garde les tuiles jusqu'à 30 km autour du tracé. Les 24 tests passent.\n\nLe cache pèse environ 80 Mo pour une zone de montagne. Je peux le limiter à 50 Mo en baissant le niveau de zoom le plus fin."),
        ("next", "Les cartes d'une rando se téléchargent avant le départ. Rien n'est commité.",
         "Je limite le cache à 50 Mo ?", ["Oui, limite-le", "Garde 80 Mo"]),
    ]
offline = session(offline_path, "Cartes hors ligne", turns, age=4 * MINUTE, backups=backups,
                  branch="main" if asking else "worktree-cartes-hors-ligne")
if not asking:
    write(os.path.join(home, ".claude", "file-history", offline, "fiche-rando@v2"), trail_page(button=False))

session(atlas, "Écran de profil", [
    ("user", "Ajoute un écran de profil avec la photo, le total de kilomètres et les sommets gravis."),
    ("tools", [("Read", {"file_path": os.path.join(atlas, "Sources/AtlasApp.swift")})]),
], age=10, working=("Edit", {"file_path": os.path.join(atlas, "Sources/ProfileView.swift")}))

session(atlas, "Import GPX", [
    ("user", "Je veux pouvoir importer un fichier GPX depuis Fichiers."),
    ("tools", [("Write", {"file_path": os.path.join(atlas, "Sources/GPXImporter.swift")})]),
    ("assistant", "L'import GPX est prêt : on choisit un fichier, Atlas en tire le tracé, le dénivelé et la durée."),
], age=at_hour(1, 13, 12))

session(atlas, "Tracé en direct", [
    ("user", "Enregistre le tracé pendant la marche."),
    ("tools", [("Write", {"file_path": os.path.join(atlas, "Sources/TrackRecorder.swift")})]),
    ("assistant", "Le tracé suit la position toutes les dix secondes et se lisse dans les virages."),
], age=at_hour(3, 18, 40))

session(pebble, "Widget de bureau", [
    ("user", "Un widget qui montre le temps restant du pomodoro en cours."),
    ("tools", [("Write", {"file_path": os.path.join(pebble, "Widget/PebbleWidget.swift")})]),
    ("assistant", "Le widget affiche le temps restant et la tâche en cours. Il faut une App Group pour partager l'état."),
    ("next", "Le widget est prêt mais l'app et le widget ne partagent pas encore leur état.",
     "Je crée l'App Group group.pebble ?", ["Oui", "Choisis un autre nom"]),
], age=9 * MINUTE)

session(pebble, "Sons de fin de séance", [
    ("user", "Propose trois sons doux pour la fin d'une séance."),
    ("assistant", "J'ai ajouté Cloche, Bois et Vague, réglables dans les préférences."),
], age=at_hour(2, 11, 5))

session(lumen, "Galerie en grille", [
    ("user", "Passe la galerie en grille façon magazine."),
    ("tools", [("Edit", {"file_path": os.path.join(lumen, "index.html")})]),
    ("assistant", "La galerie est en grille : les photos verticales prennent deux lignes, les panoramas deux colonnes."),
], age=at_hour(6, 16, 20))

session(lumen, "Légendes des photos", [
    ("user", "Affiche la légende au survol."),
    ("assistant", "La légende monte du bas de la photo, avec le lieu et l'année."),
], age=at_hour(14, 10, 0))

session(lumen, "Page à propos", [
    ("user", "Écris la page à propos."),
    ("assistant", "La page tient en trois paragraphes et un portrait."),
], age=at_hour(21, 9, 30))

session(harbor, "Règles de tri", [
    ("user", "Range les PDF dans Documents et les images dans Images, par mois."),
    ("assistant", "Harbor lit maintenant ses règles dans ~/.harbor.toml et range par mois."),
], age=at_hour(4, 17, 45))

session(echo, "Transcription en direct", [
    ("user", "Affiche le texte pendant l'enregistrement."),
    ("assistant", "Le texte s'affiche au fur et à mesure, avec une demi-seconde de retard."),
    ("next", "La transcription s'affiche pendant l'enregistrement, en français seulement.",
     "J'ajoute l'anglais ?", ["Oui", "Plus tard"]),
], age=12 * MINUTE)

positions = {atlas: [60, 108], pebble: [540, 180], lumen: [1020, 132], harbor: [1020, 444], "kobo.en-vrac": [756, 612], echo: [1700, 300]}
if long:
    wordy = make_project("application-de-gestion-des-randonnees-en-montagne", {"README.md": "# Randonnées\n"})
    positions |= {wordy: [540, 108], pebble: [540, 1500], "kobo.en-vrac": [1020, 800]}
    git(wordy, "checkout", "-q", "-b", "fonctionnalite/telechargement-des-cartes-hors-ligne-par-region")
    session(wordy, "Refaire entièrement la page des préférences avec la synchronisation et les notifications", [
        ("user", "Refais les préférences."),
        ("assistant", "J'ai trois pistes, avec des compromis différents."),
        ("next", "Trois pistes sont prêtes et décrites dans le dossier de notes du projet, sans rien commiter pour l'instant.",
         "Quelle organisation veux-tu pour la page des préférences, sachant que la synchronisation demande un écran de plus et que les notifications dépendent du système ?",
         ["Une seule page avec des sections repliables", "Des onglets comme les Réglages de macOS", "Une fenêtre par sujet"]),
    ], age=2 * MINUTE)
    session(wordy, "Question ouverte", [
        ("user", "Trouve un nom."),
        ("next", "Il manque un nom.", "Comment veux-tu appeler la fonction ?", []),
    ], age=3 * MINUTE)
    session(wordy, "Sans question", [
        ("user", "Explique le cache."),
        ("assistant", "Le cache garde les tuiles déjà vues. " * 12),
    ], age=5 * MINUTE)
    session(wordy, "Migration de la base de données locale vers le nouveau format", [("user", "Migre la base.")], age=8,
            working=("Edit", {"file_path": os.path.join(wordy, "Sources/Persistence/DatabaseMigrationCoordinatorWithAVeryLongName.swift")}))
    for index in range(9):
        session(wordy, f"Ancienne session numéro {index + 1} au titre un peu trop long pour tenir", [
            ("user", "Vieille demande."), ("assistant", "Fait."),
        ], age=at_hour(index + 1, 10, 0))

ideas = [
    {"text": "Partager une rando avec un lien", "projectPath": atlas},
    {"text": "Statistiques de la semaine", "projectPath": pebble},
    {"text": "Une appli pour suivre mes plantes", "projectPath": None},
]
if long:
    ideas.append({"text": "Prévoir un mode collaboratif où plusieurs personnes préparent la même randonnée, avec les étapes, le matériel et les horaires de chacun", "projectPath": None})
write(os.path.join(app_support, "ideas.json"), json.dumps([
    {"id": str(uuid.uuid4()).upper(), "text": idea["text"],
     **({"projectPath": idea["projectPath"]} if idea["projectPath"] else {}),
     "createdAt": datetime.fromtimestamp(now - 2 * HOUR - index * 600, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}
    for index, idea in enumerate(ideas)], ensure_ascii=False))
write(os.path.join(app_support, "project-looks.json"), json.dumps({
    atlas: {"glyph": "mountain.2"}, pebble: {"glyph": "stopwatch"}, lumen: {"glyph": "photo"},
    harbor: {"glyph": "square.and.arrow.down"}, echo: {"glyph": "waveform"},
}, ensure_ascii=False))

workflow(atlas, "Idée vers livraison", [
    ("trigger", "Idée lancée", "Depuis une note"),
    ("localAI", "Consigne", "Écris la consigne à partir de l'idée"),
    ("claude", "Planifier", "Sans coder"),
    ("human", "Valider le plan", "Le plan proposé"),
    ("claude", "Coder", "Copie de travail"),
    ("check", "Tests OK ?", "swift test"),
    ("human", "Valider la fusion", "Le diff"),
    ("action", "Fusion + journal", "git merge"),
], failure=(5, 4))
workflow(harbor, "Correction de bug", [
    ("trigger", "Bug signalé", "Quand tu décris un bug"),
    ("claude", "Corriger", "Corrige le bug sans toucher au reste"),
    ("check", "Tests OK ?", "Lancer les tests du projet"),
    ("human", "Valider", "La correction"),
    ("action", "Fusion", "git merge"),
], failure=(2, 1))
write(os.path.join(app_support, "workflow-runs.json"), json.dumps([{
    "id": str(uuid.uuid4()).upper(), "repositoryPath": atlas, "workflowName": "Idée vers livraison",
    "request": "Importer un fichier GPX", "startedAt": now - at_hour(1, 12, 40) - 978307200, "endedAt": now - at_hour(1, 13, 10) - 978307200,
    "outcome": "Terminé", "succeeded": True,
    "steps": [{"title": "Planifier", "kind": "claude", "outcome": "fait", "output": "Un importateur, un test par format."},
              {"title": "Tests OK ?", "kind": "check", "outcome": "fait", "output": "21 tests, 0 échec"}],
}], ensure_ascii=False))

# Where the groups are on the canvas, and what scripts/demo opens.
write(os.path.join(home, "demo.json"), json.dumps({
    "positions": positions,
    "atlas": wordy if long else atlas, "harbor": harbor, "empty": lumen, "session": offline, "isAsking": asking,
}, ensure_ascii=False))
print(json.dumps({"home": home, "atlas": atlas, "offline_session": offline}))
