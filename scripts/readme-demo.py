#!/usr/bin/env python3
"""Builds a demo home folder for the README pictures: four small projects, their Claude Code sessions,
a few ideas and a workflow. Run Kōbō on it with KOBO_HOME=<folder>; nothing of the real home is read."""

import json
import os
import subprocess
import sys
import time
import uuid
from datetime import datetime, timezone

home = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "build/readme-demo")
projects_root = os.path.join(home, "Projects")
claude_projects = os.path.join(home, ".claude", "projects")
app_support = os.path.join(home, "Library", "Application Support", "Kobo")
now = time.time()


def iso(at):
    return datetime.fromtimestamp(at, timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def make_project(name, files):
    path = os.path.join(projects_root, name)
    os.makedirs(path, exist_ok=True)
    for relative, text in files.items():
        file = os.path.join(path, relative)
        os.makedirs(os.path.dirname(file), exist_ok=True)
        with open(file, "w") as handle:
            handle.write(text)
    git = ["git", "-C", path, "-c", "user.name=Demo", "-c", "user.email=demo@example.com"]
    subprocess.run(["git", "init", "-q", "-b", "main", path], check=True)
    subprocess.run(git + ["add", "."], check=True)
    subprocess.run(git + ["commit", "-q", "-m", "Premier jet"], check=True)
    return path


def session(project, title, turns, age, working=False):
    """turns: list of ("user", text) / ("tools", [(name, input)]) / ("assistant", text) / ("next", recap, question, choices)."""
    sid = str(uuid.uuid4())
    folder = os.path.join(claude_projects, "".join(c if c.isalnum() else "-" for c in project))
    os.makedirs(folder, exist_ok=True)
    lines = []
    at = now - age - 60 * len(turns)
    base = {"sessionId": sid, "cwd": project, "entrypoint": "cli", "gitBranch": "main"}
    for turn in turns:
        at += 55
        kind = turn[0]
        if kind == "user":
            lines.append({**base, "type": "user", "timestamp": iso(at), "uuid": str(uuid.uuid4()),
                          "message": {"role": "user", "content": turn[1]}})
        elif kind == "tools":
            content = [{"type": "tool_use", "id": f"toolu_{uuid.uuid4().hex[:12]}", "name": name, "input": data}
                       for name, data in turn[1]]
            lines.append({**base, "type": "assistant", "timestamp": iso(at), "uuid": str(uuid.uuid4()),
                          "message": {"role": "assistant", "content": content, "stop_reason": "tool_use"}})
            for block in content:
                lines.append({**base, "type": "user", "timestamp": iso(at + 2), "uuid": str(uuid.uuid4()),
                              "message": {"role": "user", "content": [
                                  {"type": "tool_result", "tool_use_id": block["id"], "content": "ok"}]}})
        elif kind == "assistant":
            lines.append({**base, "type": "assistant", "timestamp": iso(at), "uuid": str(uuid.uuid4()),
                          "message": {"role": "assistant", "content": [{"type": "text", "text": turn[1]}],
                                      "stop_reason": "end_turn"}})
        elif kind == "next":
            lines.append({**base, "type": "assistant", "timestamp": iso(at), "uuid": str(uuid.uuid4()),
                          "message": {"role": "assistant", "content": [{
                              "type": "tool_use", "id": f"toolu_{uuid.uuid4().hex[:12]}",
                              "name": "mcp__kobo__propose_next_step",
                              "input": {"recap": turn[1], "question": turn[2], "choices": turn[3]}}],
                              "stop_reason": "tool_use"}})
    if working:
        lines.append({**base, "type": "assistant", "timestamp": iso(now - age), "uuid": str(uuid.uuid4()),
                      "message": {"role": "assistant", "content": [{
                          "type": "tool_use", "id": "toolu_working", "name": "Edit",
                          "input": {"file_path": os.path.join(project, "Sources/ProfileView.swift"),
                                    "description": "Ajoute la photo de profil"}}], "stop_reason": "tool_use"}})
    lines.append({"type": "custom-title", "customTitle": title, "sessionId": sid})
    file = os.path.join(folder, f"{sid}.jsonl")
    with open(file, "w") as handle:
        handle.write("\n".join(json.dumps(line, ensure_ascii=False, separators=(",", ":")) for line in lines) + "\n")
    os.utime(file, (now - age, now - age))
    return sid


atlas = make_project("Atlas", {
    "README.md": "# Atlas\nCarnet de randonnée pour iPhone.\n",
    "CLAUDE.md": "# Règles\n- SwiftUI uniquement\n- Les cartes doivent marcher hors ligne\n",
    "Sources/AtlasApp.swift": "import SwiftUI\n",
})
pebble = make_project("Pebble", {"README.md": "# Pebble\nMinuteur Pomodoro dans la barre des menus.\n"})
lumen = make_project("Lumen", {"README.md": "# Lumen\nPortfolio photo statique.\n", "index.html": "<!doctype html>\n"})
harbor = make_project("Harbor", {"README.md": "# Harbor\nPetit outil en ligne de commande pour ranger ses téléchargements.\n"})

offline = session(atlas, "Cartes hors ligne", [
    ("user", "Les cartes doivent marcher sans réseau pendant une rando. Tu peux t'en occuper ?"),
    ("tools", [("Read", {"file_path": os.path.join(atlas, "Sources/MapView.swift")}),
               ("Grep", {"pattern": "MKTileOverlay"})]),
    ("assistant", "Je télécharge les tuiles de la zone choisie avant le départ et je les garde en cache sur l'appareil."),
    ("tools", [("Write", {"file_path": os.path.join(atlas, "Sources/TileCache.swift")}),
               ("Edit", {"file_path": os.path.join(atlas, "Sources/MapView.swift")}),
               ("Bash", {"command": "swift test", "description": "Lancer les tests"})]),
    ("assistant", "C'est en place : un bouton **Télécharger la zone** dans la fiche d'une rando garde les tuiles jusqu'à 30 km autour du tracé. Les 24 tests passent.\n\nLe cache pèse environ 80 Mo pour une zone de montagne. Je peux le limiter à 50 Mo en baissant le niveau de zoom le plus fin."),
    ("next", "Les cartes d'une rando se téléchargent avant le départ et s'affichent sans réseau. Les tests passent ; rien n'est commité.",
     "Je limite le cache à 50 Mo ?", ["Oui, limite-le", "Garde 80 Mo"]),
], age=4 * 60)

session(atlas, "Écran de profil", [
    ("user", "Ajoute un écran de profil avec la photo, le total de kilomètres et les sommets gravis."),
    ("tools", [("Read", {"file_path": os.path.join(atlas, "Sources/AtlasApp.swift")})]),
], age=10, working=True)

session(atlas, "Import GPX", [
    ("user", "Je veux pouvoir importer un fichier GPX depuis Fichiers."),
    ("tools", [("Write", {"file_path": os.path.join(atlas, "Sources/GPXImporter.swift")})]),
    ("assistant", "L'import GPX est prêt : on choisit un fichier, Atlas en tire le tracé, le dénivelé et la durée."),
], age=26 * 3600)

session(pebble, "Widget de bureau", [
    ("user", "Un widget qui montre le temps restant du pomodoro en cours."),
    ("tools", [("Write", {"file_path": os.path.join(pebble, "Widget/PebbleWidget.swift")})]),
    ("assistant", "Le widget affiche le temps restant et la tâche en cours. Il faut une App Group pour partager l'état."),
    ("next", "Le widget est prêt mais l'app et le widget ne partagent pas encore leur état.",
     "Je crée l'App Group group.pebble ?", ["Oui", "Choisis un autre nom"]),
], age=9 * 60)

session(pebble, "Sons de fin de séance", [
    ("user", "Propose trois sons doux pour la fin d'une séance."),
    ("assistant", "J'ai ajouté Cloche, Bois et Vague, réglables dans les préférences."),
], age=3 * 86400)

session(lumen, "Galerie en grille", [
    ("user", "Passe la galerie en grille façon magazine."),
    ("tools", [("Edit", {"file_path": os.path.join(lumen, "index.html")})]),
    ("assistant", "La galerie est en grille : les photos verticales prennent deux lignes, les panoramas deux colonnes."),
], age=2 * 86400)

session(harbor, "Règles de tri", [
    ("user", "Range les PDF dans Documents et les images dans Images, par mois."),
    ("assistant", "Harbor lit maintenant ses règles dans ~/.harbor.toml et range par mois."),
], age=5 * 86400)

os.makedirs(app_support, exist_ok=True)
ideas = [
    {"text": "Partager une rando avec un lien", "projectPath": atlas},
    {"text": "Statistiques de la semaine", "projectPath": pebble},
    {"text": "Une appli pour suivre mes plantes", "projectPath": None},
]
with open(os.path.join(app_support, "ideas.json"), "w") as handle:
    json.dump([{"id": str(uuid.uuid4()).upper(), "text": idea["text"],
                **({"projectPath": idea["projectPath"]} if idea["projectPath"] else {}),
                "createdAt": datetime.fromtimestamp(now - 7200 - index * 600, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}
               for index, idea in enumerate(ideas)], handle, ensure_ascii=False)

steps = [
    ("trigger", "Idée lancée", "Quand une idée du projet est lancée"),
    ("localAI", "Consigne", "Écris la consigne à partir de l'idée"),
    ("claude", "Planifier", "Propose un plan, sans coder"),
    ("human", "Valider le plan", "Le plan proposé"),
    ("claude", "Coder", "Code le plan dans une copie de travail"),
    ("check", "Tests OK ?", "swift test"),
    ("human", "Valider la fusion", "Le diff, via Island"),
    ("action", "Fusion + journal", "git merge"),
]
blocks = []
for index, (kind, title, detail) in enumerate(steps):
    # Two rows, the second one coming back from right to left under the first.
    row, column = divmod(index, 4)
    if row == 1:
        column = 3 - column
    blocks.append({"id": str(uuid.uuid4()).upper(), "kind": kind, "title": title, "detail": detail,
                   "x": 60 + column * 230, "y": 80 + row * 170, "isDisabled": False})
links = [{"from": blocks[i]["id"], "to": blocks[i + 1]["id"], "onFailure": False, "retries": 3} for i in range(len(blocks) - 1)]
links.append({"from": blocks[5]["id"], "to": blocks[4]["id"], "onFailure": True, "retries": 3})
with open(os.path.join(atlas, "workflow.json"), "w") as handle:
    json.dump({"name": "Idée → livraison", "blocks": blocks, "links": links}, handle, ensure_ascii=False, indent=2)

print(json.dumps({"home": home, "atlas": atlas, "offline_session": offline}))
