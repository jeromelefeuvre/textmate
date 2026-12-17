# Feature : Antigravity (`agy`) dans le panneau d'agents

Branche : `spike/claude-ide-integration`, comparée à `origin/main` (`f194562c`). État documenté au commit « Record the second code review in the notes ».
Lire d'abord `CLAUDE.md` (contraintes du fork, build CMake/Ninja, tests).

## Ce qui existe déjà sur la branche

51 commits au-dessus de `origin/main`. Tout le code agent vit dans `Frameworks/AgentBridge`, sauf les préférences et l'intégration à `DocumentWindow`.

### Historique

| Commit | Contenu |
|---|---|
| `0895a63a` | Déplacer le serveur IDE Claude Code dans `AgentBridge` |
| `86248ee8` | Afficher les propositions d'édition dans une diff côte à côte |
| `f9fde7b0` | Ajouter le transport ACP et une fenêtre de chat |
| `2e2dc9d2` | Ajouter le chat Claude intégré via l'API Anthropic |
| `6774a62b` | Ajouter un panneau d'agents avec terminal intégré |
| `16700b6b` | Déplacer le chat dans le panneau |
| `ac850ea7` | Une session par agent et état du panneau par projet |
| `c21c8abb` | Ajouter les onglets au panneau |
| `6394d0c5` | Installer les agents depuis les Préférences et connecter Gemini CLI en mode IDE |
| `fe5e2b28` | Ajouter Antigravity comme agent ACP : revue des éditions, modèle et mode, historique et reprise des sessions |
| `f0548f36` | Revue ACP séquentielle multi-fichiers et confirmation Gemini hors projet |
| `d8c7df1c` | Revue de code (high) : six correctifs importants (voir « Revue de code ») |
| `b1d588d4` | Détecter Claude Code dans son emplacement d'installation natif |
| `1d04148e` | Correctifs mineurs de la revue, confirmation hors projet pour Claude et ACP, dossier de projet disparu |
| `8e0dbb3d` | Préférences → Agents : l'onglet défile et la fenêtre est redimensionnable |
| `d5618653` | Ignorer `.serena/` et `graphify-out/` |
| `d13aedc9` | Mise à jour de ce document |
| `6159f3de` | Envoyer la sélection à l'agent (⌥⌘K) |
| `c17ca4ad` | Point sur les onglets qui demandent l'attention, rebond du Dock |
| `99a5547c` | Zone de saisie du chat façon Antigravity, écran d'accueil, alerte de quota |
| `580af269` | Icônes des agents dans les onglets et le menu |
| `8d32a7de` | Codex dans le chat via l'adaptateur ACP, au lieu du terminal |
| `4e9f743b` | « Claude (chat) » via l'adaptateur ACP, à côté de Claude Code |
| `18b8d45b` | Icône de Claude Code |
| `6aa17422` | Icône de Claude (API key) |
| `9480a50c` | Icône de Antigravity |
| `fbb5ddeb` | Icône de Gemini CLI |
| `1e154ce9` | Réponses des agents en Markdown, messages de l'utilisateur dans un bloc grisé |
| `263627d2` | Plus de choix d'agent sous les onglets (le « + » suffit), menu contextuel des onglets, icônes visibles dans le menu « + » |
| `fb6fb93c` | Reprendre une session précédente : bouton 🕘 en haut à droite de la session |
| `8402725e` | Barre d'onglets du panneau aussi haute que l'en-tête de l'explorateur |
| `bcc69f15` | Fermer un onglet sans confirmation, même si son agent travaille |
| `b9143ed7` | Heure d'envoi au-dessus de chaque message de l'utilisateur dans le chat |
| `7322246f` | Onglets nommés d'après leur session, renommage par double-clic |
| `d4227c31` | Défilement horizontal des onglets, flèches à droite |
| `b253aed2` | Onglets restaurés avec leur nom et leur session à la réouverture |
| `9f1e0efe` | Agents personnalisés dans Préférences → Agents (chat ACP ou terminal) |
| `27e4124d` … `1652c6d3` | Seconde revue de code : 13 correctifs, un commit chacun (voir « Revue de code ») |
| (ce commit) | Seconde revue consignée dans ce document |

### Architecture

**Couche éditeur, indépendante des protocoles**
- `AgentEditorContext` : un par fenêtre projet. Dossiers du projet, sélection courante (KVO, coalescée ; lignes base 0, colonnes UTF-16), contenu d'un fichier depuis le buffer ou le disque, `workspacePathForPath:` qui confine les chemins au projet (liens symboliques compris). Observateurs `AgentEditorContextObserver`.
- `AgentDiffReview` : fenêtre de diff côte à côte, Accept / Reject / Dismissed. N'écrit rien elle-même : c'est l'appelant qui décide. Panneaux TextKit 1 obligatoires (`initUsingTextLayoutManager:NO`).
- `agent_diff.{h,cc}` : modèle de diff pur C++ sur `vendor/xdiff`, testé (`tests/t_agent_diff.cc`).

**Agents qui se connectent à TextMate (TextMate est le serveur)**
- `ClaudeIDEServer` : protocole IDE de Claude Code (non documenté, lu dans le binaire `claude` 2.1.x). WebSocket local `Network.framework`, sous-protocole `mcp`, en-tête `X-Claude-Code-Ide-Authorization`, lockfile `~/.claude/ide/<port>.lock` (`CLAUDE_CONFIG_DIR` le déplace). Outils `openDiff`, `close_tab`, `closeAllDiffTabs`, `getDiagnostics` ; notification `selection_changed`. `CLAUDE_CODE_SSE_PORT` force la connexion à une fenêtre précise.
- `GeminiIDEServer` + `GeminiHTTP` : spécification « IDE companion » de Gemini CLI. MCP sur HTTP local (`POST /mcp`, flux SSE en `GET /mcp`), Bearer token, fichier de découverte `$TMPDIR/gemini-ide-<uid>/gemini-ide-server-<pid>-<port>.json`, `ide/contextUpdate`, `openDiff` / `closeDiff`, `ide/diffAccepted` / `ide/diffRejected`. Variables `GEMINI_CLI_IDE_SERVER_PORT`, `GEMINI_CLI_IDE_PID`, etc. Un client MCP local simulant Gemini a validé l'avertissement et l'ouverture de diff hors projet; le vrai Gemini CLI n'a pas été testé.

**Agents que TextMate pilote (TextMate est le client)**
- `AgentSession.h` : protocole commun aux moteurs de chat (états, délégué : texte, pensée, outils, plan, permission, fin de tour).
- `AcpConnection` (JSON-RPC sur stdio via `/bin/zsh -lc`) et `AcpClient` (ACP v1 : `initialize`, `session/new`, `session/prompt`, `session/cancel`, `session/update`, `session/request_permission`, `fs/read_text_file` servi depuis les buffers, `fs/write_text_file` passé par `AgentDiffReview`).
- `AnthropicAgent` + `AnthropicSupport` : boucle d'agent dans TextMate sur l'API Messages (SSE `NSURLSession`), outils `read_file`, `list_directory`, `search_files`, `edit_file`, `write_file`, tous confinés au projet, écritures via `AgentDiffReview`. Reprises 429/5xx/529, repli serveur `fallbacks: "default"`, historique remis à l'état d'avant le tour en cas d'annulation. `ANTHROPIC_API_KEY` et `ANTHROPIC_BASE_URL` respectés. Clé dans le Trousseau (`Preferences/src/AgentKeychain`).

**Le panneau**
- `DocumentWindowController.sidePaneView` (`Frameworks/DocumentWindow`) : `NSSplitView` autour de la disposition du projet, largeur mémorisée (`sidePaneWidth`).
- `AgentPty` : `forkpty` via le shell de connexion. `AgentTerminalView` : xterm.js (`vendor/xterm`, 6.0.0, MIT, crédité dans `Legal.md`) dans un `WKWebView`, page `resources/AgentTerminal/terminal.html`, copiée dans `Contents/Resources/AgentTerminal`.
- `AgentChatViewController` : vue de chat pour un `AgentSession`.
- `AgentPaneController` : barre d'onglets (`AgentPaneTab`, une session par onglet), menu d'agent de l'onglet actif, groupes « Your account » (agents en terminal et Antigravity ACP) et « In TextMate » (Claude par API, agent ACP des Préférences). Les vues des onglets cachés restent dans la hiérarchie (masquées) pour que WebKit ne suspende pas un terminal en arrière-plan. Les sessions ACP exposent les choix de modèle/mode et, si supporté, l'historique et la reprise.
- `AgentBridge` : attache contexte, serveurs IDE et panneau à chaque fenêtre ; menu Window → Show Agent Pane (⌃⌘A) ; état par projet dans le réglage `agentPaneState` (visibilité, agents des onglets, onglet actif ; 100 projets max), restauré à la réouverture.

**Préférences → Agents** (`Frameworks/Preferences/src/AgentsPreferences.mm`)
- `AgentInstallations` : liste des agents en ligne de commande (`claude`, `gemini`, `codex`), détection dans le shell de connexion (chemin, version, présence de npm), commande d'installation, `install:` qui l'exécute. Notification `AgentInstallationsDidChangeNotification` écoutée par le panneau.
- Lignes ✓/✗ par agent, boutons Install / Update, « Check Again », aide Node.js.
- Cases `claudeIDEServerEnabled` et `geminiIDEServerEnabled` (libellée « Let Gemini CLI connect to TextMate » dans l'interface), clé API et modèle Anthropic (`anthropicModel`), commande de l'agent ACP (`agentCommand`).

### État et validation

- Le parcours Antigravity ACP a été testé manuellement par l'utilisateur : démarrage authentifié, édition, diff, acceptation/refus et permissions.
- Le choix de modèle/mode et l'historique/reprise ACP sont implémentés. Les sessions Antigravity réelles ont affiché deux diffs successives; accepter la première puis refuser la seconde modifie le premier fichier seulement. C'est le comportement attendu lorsque l'agent envoie deux demandes de permission séparées : un refus ne revient pas sur une modification déjà acceptée.
- `AcpPermissionDiffs` gère aussi plusieurs blocs diff dans une même demande ACP : TextMate prévalide toutes les propositions puis les montre une par une. L'opération est autorisée seulement après acceptation de toutes les diffs de cette même demande; refus ou fermeture annule cette demande. L'essai Antigravity observé a envoyé deux demandes séparées, il ne valide donc pas le cas d'un seul appel ACP contenant plusieurs blocs.
- Pour Gemini hors projet, un client MCP local a appelé `openDiff`; l'avertissement puis l'ouverture de la diff ont été validés. Cela ne nécessite pas Gemini CLI ni une clé API.
- **Fichiers hors projet, tous agents** (`1d04148e`) : Claude Code (`openDiff` du serveur IDE) et les agents ACP (Antigravity compris) affichent aussi un avertissement « … wants to edit a file outside this project » avant la diff. Côté ACP, une diff hors projet est désormais reconstruite et revue ; avant, TextMate retombait sur l'alerte Allow/Deny sans signaler le chemin. Refuser répond `DIFF_REJECTED` (Claude) ou l'option `reject` (ACP).
- **Limite des modes Antigravity :** en mode « Accept edits » ou « Auto », `agy` écrit sans envoyer `session/request_permission`; TextMate ne voit alors ni diff ni avertissement. La revue ne s'applique qu'en mode « Default ».
- **Limite Gemini :** l'avertissement concerne uniquement une proposition passée par l'outil MCP TextMate `openDiff`. L'outil natif Gemini CLI `File` écrit directement et contourne le serveur IDE; TextMate ne peut pas intercepter ce chemin avec l'intégration actuelle. Le vrai Gemini CLI n'a pas été testé, car le compte Google gratuit ne le prend plus en charge et l'utilisateur n'a pas de clé API.
- Claude Code par `/ide`, sélection, diffs, ACP factice, onglets, sessions par onglet, restauration du panneau et installation depuis les Préférences ont été validés au cours du travail.
- Chat Anthropic contre la vraie API et Codex n'ont pas été validés manuellement.
- Dossier de projet supprimé ou déplacé : les agents ACP et en terminal affichent « The project folder no longer exists » au lieu de l'erreur de lancement brute.
- Préférences → Agents est plus haut que beaucoup d'écrans : l'onglet défile et la fenêtre se redimensionne (`8e0dbb3d`). La ligne d'aide Node.js est masquée avec sa ligne de grille quand npm est présent.
- Envoyer la sélection à l'agent (⌥⌘K) a été validé par l'utilisateur avec un onglet Claude Code, un onglet chat et le panneau fermé.
- Point d'attention validé par l'utilisateur : rebond du Dock quand Claude Code demande une permission depuis une autre application, point sur l'onglet Claude Code en arrière-plan avec la fenêtre de diff.
- Nouvelle zone de saisie et écran d'accueil validés par l'utilisateur sur des onglets Antigravity, y compris restaurés à la réouverture. L'alerte de quota n'a pas pu être déclenchée.
- Codex par l'adaptateur ACP validé par l'utilisateur (chat et revue de diff). L'adaptateur Claude (`@agentclientprotocol/claude-agent-acp`) a ensuite été intégré comme « Claude (chat) » et validé par l'utilisateur (voir section 8).
- Rendu Markdown du chat validé par l'utilisateur dans un onglet Codex, après correction de la largeur des blocs.
- Suppression du choix d'agent sous les onglets, menu contextuel et icônes du menu « + » : commités à la demande de l'utilisateur.
- Une compilation a signalé des warnings préexistants dans des fichiers hors de ce changement (tableaux variables C++, API AppKit dépréciée, variable inutilisée). Un warning de capture forte introduit dans la revue ACP a été corrigé; les fichiers ObjC++ modifiés ont ensuite compilé sans ce warning.

### Tests automatisés

`AgentBridge_test` : 54 tests, tous passés (`build/Frameworks/AgentBridge/AgentBridge_tests --no-parallel -v`). Fichiers : `t_agent_diff.cc`, `t_anthropic_support.mm`, `t_agent_pty.mm` (dont un test qui vérifie qu'un descripteur ouvert après la fin d'un agent n'est pas touché), `t_gemini_http.mm` (dont `GeminiTruncateUTF8`), `t_agent_write_file.mm` (lien symbolique suivi, permissions conservées, dossiers créés, et `test_mention_text` pour la référence `@chemin#L5-10`) `t_acp_permission.mm` (extraction et reconstruction des diffs ACP) et `t_agent_markdown.mm` (une ligne par ligne source, styles en ligne, liens, titres et listes, blocs de code, bloc non fermé, largeur d'un bloc de code mesurée par la mise en page) et `t_agent_session_history.mm` (nom du dossier de projet de Claude Code, titres, ordre, limite, sessions vides ignorées, titre d'onglet tiré d'une question, existence d'une session Claude Code). `Preferences_test` couvre aussi la migration de l'ancien réglage ACP vers les agents personnalisés et leur nom par défaut. Les sources de test doivent rester ASCII (`\u2022` plutôt que « • ») : `bin/gen_test` refuse les autres octets selon la locale.

### Revue de code

Une revue `/code-review` (niveau high) de toute la branche a relevé 10 points, tous corrigés :

| Point | Correctif |
|---|---|
| `AgentPty` : descripteur du pty fermé deux fois, lecture sur un fd réutilisé | le descripteur est oublié dès sa fermeture (`d8c7df1c`) |
| `GeminiIDEServer` : sélection (copie du buffer entier) calculée à chaque mouvement du curseur, même sans Gemini | calcul seulement si un flux d'événements est ouvert (`d8c7df1c`) |
| Panneau : environnement (port IDE) figé à la création de l'onglet | demandé à chaque lancement, relance avec Entrée comprise (`d8c7df1c`) |
| `AcpClient` : la fin d'une ancienne connexion détruisait la nouvelle | rappels ignorés pour une connexion remplacée (`d8c7df1c`) |
| `search_files` : blocage 30 s quand stderr de grep remplit son tampon | lecture des deux sorties en parallèle, résultats gardés si grep sort en 2 (`d8c7df1c`) |
| Écriture atomique : lien symbolique remplacé, permissions perdues | `AgentWriteFile` suit le lien et rétablit les permissions (`d8c7df1c`) |
| `strongSelf->` sans test de nil dans les fins de revue | vérification ajoutée (`1d04148e`) |
| `ClaudeIDEServer openDiff` sans contrôle hors projet | avertissement comme pour Gemini (`1d04148e`) |
| Largeur du panneau enregistrée au redimensionnement de la fenêtre | enregistrée seulement au glissement du séparateur (`1d04148e`) |
| Troncature de la sélection Gemini au-delà de 16 Ko | `GeminiTruncateUTF8`, coupe exacte sur une frontière de caractère (`1d04148e`) |

Une seconde revue `/code-review` de la branche, après les agents personnalisés, a relevé 13 points, tous corrigés, un commit chacun :

| # | Point | Correctif | Commit |
|---|---|---|---|
| 1 | Vider la commande d'un agent personnalisé faisait planter TextMate (commande nil dans `AcpConnection` et `argv`) | `startSessionForTab:` n'ouvre rien sans commande et l'affiche | `27e4124d` |
| 2 | Retirer une ligne en pleine édition enregistrait le texte dans la mauvaise ligne | Fin d'édition avant de déplacer les lignes ; ligne demandée au tableau (`rowForView:`), plus de `tag` | `2d5dae73` |
| 3 | Fermer les Préférences en pleine saisie perdait le texte | Enregistrement à chaque frappe (`controlTextDidChange:`) | `326d8937` |
| 4 | Un onglet non restaurable décalait l'onglet sélectionné | Onglet sélectionné repéré pendant la restauration, sinon le plus proche avant | `4fb40d93` |
| 5 | L'onglet d'un agent supprimé continuait, puis disparaissait à la réouverture | L'onglet s'arrête, indique la suppression, bouton « Close Tab » | `973dd668` |
| 6 | Une modification dans les Préférences n'atteignait pas l'onglet affiché | Suivi de `NSUserDefaultsDidChangeNotification`, appliqué après 1 s de pause | `a98c984d` |
| 7 | Un `openDiff` mal typé de Claude Code faisait planter TextMate | Types de `method`, `params`, `arguments` et des champs vérifiés ; erreur MCP sinon | `86636d2b` |
| 8 | Agents chat et détection d'installation sans le PATH de `.zshrc` (nvm, volta) | `AgentShell` : PATH d'un shell de connexion interactif lu une fois au démarrage, donné aux deux (sans `-i`, qui pourrait écrire dans le flux ACP) | `11d03bd0` |
| 9 | Une session choisie par « Show All Sessions… » n'était pas gardée | Session retrouvée comme la plus récemment écrite depuis le lancement | `58fd931d` |
| 10 | Le délai d'installation ne s'appliquait pas quand curl ou npm tenaient le tube | Shell dans son propre groupe de processus (`sh` avec `set -m`), tout le groupe tué ; vérifié par un programme de test | `9766c310` |
| 11 | Sécurité : les liens des réponses ouvraient tout schéma (`file://`, schémas d'application) | `textView:clickedOnLink:` n'ouvre que http, https et mailto | `a5205f71` |
| 12 | Sécurité : jeton du fichier de verrou Claude lisible un instant par d'autres utilisateurs | Fichier temporaire ouvert en 0600 puis renommé, comme pour Gemini | `3cf1c886` |
| 13 | Sécurité : identifiant de session Claude inséré sans guillemets dans la commande shell | Identifiants limités à lettres, chiffres et tirets (`AgentIsClaudeSessionIdentifier`), et cités | `1652c6d3` |

Ces correctifs compilent et les tests passent ; ils n'ont pas encore été vérifiés à la main dans l'application.

## Pourquoi

Gemini CLI refuse les comptes Google gratuits (« This client is no longer supported for Gemini Code Assist for individuals… migrate to Antigravity »). Google a remplacé Gemini CLI par **Antigravity CLI** (`agy`) pour ces comptes. L'utilisateur a Antigravity installé et connecté : `agy` est utilisable sans clé API Gemini, avec le quota Antigravity de l'utilisateur.

Objectif : proposer Antigravity dans le panneau d'agents (Window → Show Agent Pane, ⌃⌘A), avec les edits validés dans la vue de diff de TextMate.

## Faits vérifiés sur `agy` 1.5.18

- Binaire : `~/.gemini/bin/agy` (Mach-O arm64). **Pas dans le PATH** par défaut (`agy install` l'y ajoute). Version dans `~/.gemini/bin/agy.version.json` ou `agy --version`.
- `agy acp` démarre un serveur **ACP sur stdio**, protocole version 1, comme `AcpClient` l'attend.
- `initialize` → `agentInfo: { name: "Antigravity ACP Server", version: "1.5.18" }`, `authMethods` : `oauth-personal`, `oauth-business`, `gemini-api-key`, `agent-platform`. Avec un compte déjà connecté (`~/.gemini/antigravity-acp/settings.json` : `{"auth":{"type":"oauth-personal"}}`), `session/new` réussit directement, sans `authenticate`.
- `agy acp --login` : connexion Google interactive, puis sortie. À proposer quand `session/new` échoue pour authentification.
- `session/new` renvoie aussi `models` (`availableModels`, `currentModelId`), `modes` (`default`, `accept-edits`, `auto`, `plan`) et `configOptions`; le chat ACP les expose dans le menu Settings.
- **`agy` n'utilise pas** `fs/read_text_file` ni `fs/write_text_file` : il lit et écrit les fichiers lui-même. Il ne demande pas non plus `terminal/*`.
- **Avant chaque edit**, il envoie `session/request_permission` avec le diff, et attend la réponse. Exemple réel (chemins raccourcis) :

```json
{"jsonrpc":"2.0","method":"session/request_permission","id":"1","params":{
  "sessionId":"…",
  "toolCall":{
    "sessionUpdate":"tool_call","toolCallId":"call_…","name":"edit_file","kind":"edit","status":"pending",
    "title":"File addition.py",
    "locations":[{"path":"/…/acp-proj/addition.py"}],
    "rawInput":{"Path":"/…/addition.py","Target":"#!/usr/bin/env python3","Replacement":"# probe"},
    "content":[{"type":"diff","path":"/…/addition.py","oldText":"#!/usr/bin/env python3","newText":"# probe"}]
  },
  "options":[{"optionId":"allow","name":"Allow","kind":"allow_once"},{"optionId":"deny","name":"Deny","kind":"reject_once"}]
}}
```

  Répondre `{"outcome":{"outcome":"selected","optionId":"deny"}}` fait échouer l'edit (`tool_call_update` `status: "failed"`) et le fichier reste intact (vérifié par MD5).
- `oldText`/`newText` sont des extraits (le remplacement), pas nécessairement le fichier entier. Pour un nouveau fichier, `oldText` peut être absent ou `null`; l'implémentation traite alors `newText` comme le contenu complet.
- `--ide-mcp-port` sert seulement à ce que l'hôte fournisse des outils MCP supplémentaires à `agy` (via `nc`). **Inutile ici** : ne pas l'implémenter.

Scripts de sonde utilisés (à recréer si besoin, ils étaient dans un scratchpad temporaire) : un client ACP Python qui envoie `initialize`, `session/new`, un prompt, et refuse toutes les permissions en journalisant chaque message.

## Fonctionnalités livrées

### 1. Antigravity comme agent du panneau — terminé

- `AgentInstallations` détecte `agy` dans le shell de connexion ou sous `~/.gemini/bin/agy`; TextMate ne l'installe pas et affiche son origine Antigravity dans les Préférences.
- Antigravity apparaît dans « Your account » comme agent ACP, lancé par `AcpClient` dans un chat par onglet.
- Un échec d'authentification donne l'instruction `agy acp --login` ou demande d'ouvrir Antigravity.

### 2. Revue des éditions ACP — terminé

- `AcpPermissionSupport` extrait les blocs diff, reconstruit le contenu depuis le fichier disque et choisit l'option ACP correspondante. En cas de diff invalide, l'interface revient à l'alerte de permission.
- Chaque diff ACP est présentée dans `AgentDiffReview`; TextMate n'écrit pas le fichier, l'agent le fait après approbation.
- Plusieurs blocs dans une même demande sont prévalidés puis montrés un par un. La demande n'est autorisée qu'après acceptation de tous; un refus refuse la demande, une fermeture l'annule. Des demandes ACP distinctes restent indépendantes : accepter la première puis refuser la seconde conserve la première modification.
- L'arrêt ou l'annulation ferme la revue et répond `cancelled` sans réponse en double.

### 3. Gemini : confirmation pour les chemins hors projet — terminé

- Lorsqu'un client appelle le MCP TextMate `openDiff` avec un chemin hors du projet (y compris un lien symbolique sortant), TextMate affiche une confirmation supplémentaire avant d'ouvrir la diff.
- Cette confirmation ne couvre pas les écritures effectuées directement par l'outil natif Gemini CLI `File`; celles-ci ne passent pas par `GeminiIDEServer`.
- Validation sans Gemini CLI : un client MCP local lit le fichier de découverte privé et appelle `tools/call` / `openDiff` sur un chemin extérieur. L'utilisateur a confirmé que l'avertissement et la diff s'affichent.
### 4. Envoyer la sélection à l'agent — terminé

- Window → « Send Selection to Agent » (⌥⌘K, comme VS Code) ; le titre devient « Send File to Agent » sans sélection. Le menu est actif dès que le document a un chemin.
- `AgentMentionText` construit `@chemin#L5` ou `@chemin#L5-10`, relatif au premier dossier du projet qui contient le fichier, absolu sinon. Une sélection de lignes entières (fin en colonne 0) ne compte pas la ligne suivante.
- Onglet terminal (Claude Code, Gemini CLI, Codex) : la référence est collée dans la saisie (`tmPaste`, collage entre crochets de xterm.js), sans Entrée. Si l'agent démarre encore, elle est mise en attente et collée 1,5 s après le lancement.
- Onglet chat (API Anthropic, ACP) : la référence s'ajoute au message en cours et « Include selection » est cochée.
- Le panneau s'ouvre s'il est masqué ; la référence attend la fin de la détection des agents et la création de l'onglet.
- La notification `at_mentioned` du protocole IDE de Claude Code n'est pas utilisée : elle irait à tous les onglets Claude de la fenêtre, pas seulement à l'onglet actif.
- Limite : un chemin avec des espaces est envoyé sans guillemets.

### 5. Onglets qui demandent l'attention — terminé

- Un onglet en arrière-plan affiche un point (couleur d'accent) quand son agent attend l'utilisateur ; la bulle d'aide donne la raison. Le point disparaît quand l'onglet est affiché. Si TextMate n'est pas l'application active, le Dock rebondit une fois (`requestUserAttention:NSInformationalRequest`), même pour l'onglet affiché.
- Chat (API, ACP) : fin de tour, erreur, demande de permission ou revue de diff (`AgentChatViewController.attentionHandler`).
- Terminal : bip (`term.onBell`), notification OSC 9 (sauf `9;4`, la progression) ou OSC 777 `notify`, et fin du processus (`AgentTerminalView.attentionHandler`).
- Claude Code n'envoie aucune notification à un terminal inconnu (`TERM_PROGRAM=TextMate`). TextMate le lance avec `--settings '{"hooks":{"Notification":…}}'`, qui s'ajoute aux réglages de l'utilisateur sans les modifier. Le hook `resources/AgentTerminal/claude-notify.rb` (Ruby système) reçoit le message sur stdin. Les hooks n'ont pas de terminal de contrôle (`/dev/tty` : « Device not configured ») : le script remonte ses ancêtres avec `ps -o tty=,ppid=` jusqu'au terminal de Claude et y écrit l'OSC 9. Le hook se déclenche pour les permissions et après ~60 s d'attente d'une réponse.
- Les diffs de Claude Code et Gemini passent par le serveur IDE, pas par le hook : `ClaudeIDEServer` / `GeminiIDEServer.diffHandler` prévient le panneau (« Proposed an edit ») et la diff s'ouvre tout de suite. Le serveur IDE est partagé par la fenêtre : tous les onglets en cours sur cet agent sont marqués.
- `AgentTerminalView.displayName` garde le nom court de la commande dans les messages (« exited », « Could not start ») malgré l'option `--settings`.

### 6. Zone de saisie du chat façon Antigravity — terminé

- Concerne tous les onglets chat (`AgentChatViewController` : Antigravity, ACP, Claude par clé API).
- Boîte arrondie (`AgentComposerBox`) : en haut le dossier du projet et la case « Selection » ; au milieu le message (`NSTextView`, s'agrandit jusqu'à 8 lignes ; Entrée envoie, Maj/Option+Entrée passe à la ligne ; on peut taper pendant que l'agent travaille) ; en bas « + », le sélecteur modèle/effort et un bouton d'envoi rond (flèche, carré « Stop » pendant un tour). Un clic dans la boîte va au message ; le texte d'aide (`AgentPassThroughLabel`) laisse passer les clics.
- « + » : Include Selection, Mention Current File (`@fichier`), Resume Session (remplace le bouton History).
- Sélecteur « Gemini 4 Hydrogen High ⌄ » (remplace Settings) : section Model où le modèle courant ouvre le sous-menu Thinking Level, section Mode avec les descriptions en sous-titre (macOS 14.4+), autres options de l'agent, puis l'offre du compte et « Upgrade… ».
- `AcpClient.accountTier` lit `_meta.antigravity.tier` de `session/new` (`name`, `upgradeUri`).
- Antigravity par ACP ne transmet que les modèles utilisables : ni les modèles payants (Claude, Gemini 4 Carbon/Neon, « Paid Pro » dans l'IDE) ni ceux dont le quota est atteint (Gemini 3.8 Flash). TextMate ne peut pas les afficher grisés.
- Écran d'accueil tant que la conversation est vide : icône, « Good to see you, <prénom>. What's next? » (prénom de `NSFullUserName()`), nom de l'agent. Il est dans un conteneur au-dessus de la vue défilante, pas dans celle-ci (`NSScrollView` place elle-même ses sous-vues).
- Alerte de quota : une erreur qui parle de quota, « resource exhausted », « rate limit », « too many requests » ou 429 s'affiche dans une carte au-dessus de la saisie (« Model quota reached », message, « Select Another Model », « Upgrade »), au lieu de la ligne rouge. Elle disparaît au changement de modèle ou d'effort. Non testée : on ne sait pas encore sous quelle forme `agy` signale un quota atteint.

### 7. Icônes des agents — terminé

- Chaque onglet du panneau affiche l'icône de son agent (14 pt) avant son nom ; le menu « + » aussi (16 pt). Validé par l'utilisateur.
- Piège : ce macOS n'affiche pas `NSMenuItem.image` dans un menu surgissant (vérifié avec un programme minimal, symbole système compris). L'icône est mise dans `attributedTitle` comme `NSTextAttachment`, qui s'affiche. Les symboles de repli sont colorés (`configurationWithHierarchicalColor:`) : une image modèle s'afficherait en noir dans un titre.
- `AgentPaneAgent iconOfSize:` prend l'icône de l'application de l'agent si elle est installée (`NSWorkspace URLForApplicationWithBundleIdentifier:`), sinon un symbole SF ; aucun logo n'est intégré à TextMate. Résultat mis en cache par agent et par taille.
- Sans correspondance, l'icône est une pièce de puzzle (`puzzlepiece.extension`) : c'est le cas de l'agent ACP personnalisé.
- Un commit par agent ajoute sa correspondance :

| Agent | Application | Symbole de repli |
|---|---|---|
| Codex | application Codex, sinon ChatGPT | `chevron.left.forwardslash.chevron.right` |
| Claude (chat) | Claude.app | `asterisk` |
| Claude Code | Claude.app (`com.anthropic.claudefordesktop`) | `asterisk` |
| Claude (API key) | Claude.app | `key` |
| Antigravity | Antigravity.app, sinon Antigravity IDE.app | `sparkles` |
| Gemini CLI | aucune | `sparkle` |

### 8. Codex par ACP — terminé

- Ni Claude Code ni Codex n'ont de mode ACP intégré ; le projet ACP publie des adaptateurs : `@agentclientprotocol/codex-acp` et `@agentclientprotocol/claude-agent-acp` (anciennement `@zed-industries/…`).
- Codex n'est plus un agent terminal : `AgentPaneAgent.codexAgent` (identifiant `codex`, inchangé pour les onglets restaurés) lance `npx -y @agentclientprotocol/codex-acp` dans le chat. Il est proposé si la commande `codex` est installée (l'adaptateur réutilise la connexion `codex login`, compte ChatGPT ou `OPENAI_API_KEY`) et si npm est présent. Une erreur de démarrage de session suggère `codex login`.
- Sans agent terminal installé, l'agent par défaut se rabat sur Antigravity puis Codex.
- « Claude (chat) » (`AgentPaneAgent.claudeACPAgent`, identifiant `claude-acp`) lance `npx -y @agentclientprotocol/claude-agent-acp` dans le chat. Il est proposé si `claude` et npm sont installés ; une erreur de session suggère `claude` puis `/login`. Claude Code reste dans le terminal à côté : il porte l'intégration IDE (`openDiff`, sélection), le hook de notification et la référence ⌥⌘K tapée dans sa saisie.
- **Réserve :** l'adaptateur repose sur le Claude Agent SDK et réutilise la connexion de Claude Code. Les conditions du SDK interdisent à un produit tiers d'offrir la connexion claude.ai sans accord d'Anthropic : acceptable pour l'usage personnel de l'utilisateur, à revoir (clé API, ou retrait de l'entrée) avant toute distribution de TextMate.

### 9. Réponses en Markdown — terminé

- Tous les onglets chat. `AgentMarkdownAttributedString` (`AgentMarkdown.mm`) rend ligne par ligne : titres, listes à puces et numérotées (retrait des sous-listes), citations, blocs de code délimités (fond gris, chasse fixe, langage en petit), séparateurs, tableaux gardés en chasse fixe. Le texte de chaque ligne passe par l'analyseur Markdown en ligne de Foundation (`NSAttributedStringMarkdownInterpretedSyntaxInlineOnlyPreservingWhitespace`) : gras, italique, code, barré, liens cliquables.
- Le résultat a exactement une ligne par ligne source : la réponse en cours est gardée en Markdown et rendue à nouveau à chaque morceau reçu, au plus une fois par passage de la boucle d'événements (`appendReplyText:` / `renderReply`). Tout autre ajout à la conversation (pensée, outil, message) termine la réponse. Un bloc de code non fermé va jusqu'à la fin.
- Les messages de l'utilisateur sont dans un bloc grisé décalé à gauche (`NSTextBlock`, un par message), sans « You: », y compris ceux rejoués à la reprise d'une session.
- Piège : un `NSTextBlock` sans largeur prend celle d'une lettre (texte sur une colonne). Les blocs ont une largeur de 100 % ; marge et remplissage sont déduits par la mise en page.
- Chaque message envoyé est précédé de son heure d'envoi (format du système, avec les secondes), en petit, grisée et alignée à droite (`appendTimestamp:`). Les messages rejoués à la reprise d'une session n'en ont pas : ACP ne transmet pas l'heure d'envoi. Onglets terminal non concernés.
- Limites : coins droits, pas de coloration syntaxique, tableaux sans grille. Aller plus loin demanderait une vue web à la place de `NSTextView`.

### 10. Un seul choix d'agent : le « + » — terminé

- La barre d'onglets a la hauteur de l'en-tête de l'explorateur de fichiers : `OakScaledUIMetric(23)` (15 pt et 4 pt de marge en haut et en bas), le trait de séparation en dessous. Calculée à l'ouverture du panneau : un changement d'échelle d'interface s'applique à la prochaine fenêtre.
- La ligne de choix de l'agent sous les onglets (`NSPopUpButton`) est supprimée : elle doublait le « + ». On ne change plus l'agent d'un onglet existant (`takeAgentFrom:` supprimé) : on ouvre un onglet avec « + ».
- Fermer un onglet l'arrête sans confirmation, même si son agent travaille : la session reste dans l'historique de l'agent (bouton 🕘), sauf pour Claude (API key) dont la conversation est perdue. Redémarrer demande toujours confirmation.
- « Restart <agent> », qui était dans ce menu, passe dans le menu contextuel de l'onglet (clic droit), avec « Close Tab » (`AgentPaneTabItemView.menuProvider`, `menuForTab:`).

### 11. Reprendre une session précédente — terminé

- Bouton 🕘 (`clock.arrow.circlepath`) par-dessus la session, en haut à droite (`_historyButton` au-dessus de `_body`, dans `bodyArea`). Il agit sur l'onglet affiché et n'apparaît pas pour un agent sans historique (Claude (API key)).
- Claude Code : les 15 dernières sessions du projet, titre et date relative ; le choix relance l'onglet avec `--resume <id>` (`AgentPaneTab.resumeArguments`, utilisé une fois au démarrage, avant l'ajout du hook de notification). « Show All Sessions… » relance avec `--resume` seul (liste de Claude Code).
- Lecture des sessions (`AgentSessionHistory.mm`) : `$CLAUDE_CONFIG_DIR` ou `~/.claude`, puis `projects/<chemin du projet, tout caractère autre qu'une lettre ou un chiffre remplacé par « - »>/<id>.jsonl`, triés par date de modification. Titre : `custom-title` (`/rename`), sinon `ai-title`, sinon le premier texte saisi (hors `isMeta` et commandes). Sessions sans texte ignorées. Si rien n'est trouvé, le chemin aux liens symboliques résolus est essayé. Format propre à Claude Code, non documenté.
- Gemini CLI : « Resume Latest Session » (`--resume latest`).
- Agents chat ACP : la liste `session/list` (`AgentChatViewController.previousSessions`, date `updatedAt`), reprise par `resumePreviousSession:`. « Resume Session » a quitté le « + » de la zone de saisie.
- Les dates sont dans le titre attribué de l'élément de menu, grisées.

### 12. Onglets nommés d'après leur session — terminé

- Nom affiché : celui donné par l'utilisateur (`customTitle`), sinon le nom automatique de la session (`automaticTitle`), sinon le nom de l'agent numéroté. Bulle d'aide : nom complet suivi de l'agent.
- Agents chat : résumé du premier message envoyé (`AgentTabTitleForPrompt` : une ligne, coupée sur un mot vers 28 caractères), remplacé par le titre que l'agent donne à sa session (ACP `session_info_update.title`, méthode facultative `agentSession:didUpdateTitle:`). À la reprise d'une session, son titre.
- Claude Code : le titre de terminal qu'il pose (OSC 0/2, `term.onTitleChange` → `AgentTerminalView.titleHandler`), sans le symbole d'état devant (« ✳ Commande ls en bash »). « Claude Code » seul est ignoré. Gemini CLI garde le nom de l'agent.
- Renommer : double-clic sur l'onglet ou clic droit → « Rename Tab… » ; Entrée valide, Échap annule, un nom vide rend le nom automatique.
- Redémarrer un onglet efface le nom automatique, garde celui de l'utilisateur.

### 13. Défilement des onglets — terminé

- Barre : [onglets qui défilent] [+] … [◀ ▶] [masquer le panneau]. Les onglets sont dans un `NSScrollView` sans barre de défilement (`AgentPaneTabScrollView`) aussi large qu'eux tant que la place suffit (contrainte de largeur à priorité 249, compression 248) ; le « + » les suit. Le « + », les flèches et le bouton de masquage ne défilent pas.
- Flèches visibles seulement quand les onglets débordent, grisées au bout ; chacune fait apparaître l'onglet caché suivant (animation 0,15 s). Trackpad, et molette (défilement vertical converti en horizontal).
- L'onglet sélectionné défile pour rester visible (`scrollTabVisible:`). L'état des flèches suit les changements de taille et de position (notifications de cadre et de limites).

### 14. Onglets restaurés avec leur nom et leur session — terminé

- `agentPaneState` garde, à côté de `tabs`, un `tabStates` par onglet : `title` (nom donné par l'utilisateur), `automaticTitle`, `session`. Enregistré à chaque changement d'état et à la fermeture de la fenêtre ou de TextMate (`rememberPaneStateForWindow:` avant `shutdown`).
- Claude Code : TextMate fixe l'identifiant d'une nouvelle session (`--session-id <uuid>`) et la reprend à la réouverture (`--resume <uuid>`) si son fichier existe encore (`AgentClaudeCodeSessionExists`, chemin résolu compris) ; sinon nouvelle session. Une reprise choisie dans 🕘 met à jour l'identifiant. Un `/clear` ou `/resume` fait dans Claude Code n'est pas vu.
- Agents chat ACP : la session courante (`currentSessionId`) est reprise après le démarrage (`AcpClient resumeSessionWhenReady:`, file `_whenReady`). L'agent crée d'abord une session vide, qui peut apparaître dans sa liste.
- Gemini CLI et Claude (API key) : seul le nom est gardé. « Restart » démarre toujours une nouvelle session.
- Validé par l'utilisateur.

### 15. Agents personnalisés — terminé

- Préférences → Agents, ligne « Custom agents » : tableau Name / Shown in / Command, boutons + et −, enregistrement immédiat. « Shown in » : Chat (agent ACP sur stdio, chat de TextMate) ou Terminal (n'importe quel agent en ligne de commande, terminal intégré). Remplace le champ unique « ACP agent ».
- Modèle partagé `AgentCustomAgents.{h,mm}` (framework Preferences) : tableau de dictionnaires `identifier`, `name`, `command`, `kind` sous la clé `customAgents`. L'ancien `agentCommand` est migré au premier accès en premier agent, identifiant `acp` conservé pour les onglets restaurés, puis supprimé. Nom par défaut tiré de la commande, `npx`/`bunx`/`uvx`/options ignorés (`AgentCustomAgentDefaultName`).
- Panneau : section « Custom » du menu « + » (agent sans commande grisé, « (no command) »), suivie de « Add Agent… » qui ouvre les Préférences. `AgentPaneAgent.customAgents` est reconstruit à chaque usage ; un onglet ouvert reprend la nouvelle commande ou le nouveau type au prochain affichage. Un agent terminal personnalisé est disponible dès qu'il a une commande (pas de détection d'installation).
- Validé par l'utilisateur.

## Contraintes du projet (rappel)

- ObjC++ avec ARC, arm64 seulement, macOS 26. Pas de Swift, pas de nouvelle dépendance.
- Les fichiers `src/*.mm` de `Frameworks/AgentBridge` sont pris automatiquement par le glob CMake ; relancer `cmake -B build` après ajout de fichiers.
- Tests : fonctions `void test_*()` dans `tests/t_*.mm`, assertions `OAK_ASSERT` / `OAK_ASSERT_EQ`. `bin/gen_test` refuse les caractères non-ASCII dans les sources de test (utiliser `é`). `OAK_ASSERT_EQ` ne marche pas sur les enums ObjC (utiliser `OAK_ASSERT(a == b)`).
- Ne pas déréférencer un pointeur `__weak` directement (`weakSelf->_ivar`) : passer par une variable forte.
- Commits uniquement à la demande de l'utilisateur, terminés par la ligne d'attribution habituelle.

## Vérification

```sh
cmake -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
ninja -C build TextMate AgentBridge_test
build/Frameworks/AgentBridge/AgentBridge_tests --no-parallel -v
```

Scénarios de validation manuelle (lancer **la version du build**, `build/Applications/TextMate/TextMate.app`, pas `/Applications/TextMate.app`) :

1. Préférences → Agents : Antigravity ✓ avec sa version, sans bouton Install.
2. Panneau (⌃⌘A) → + → Antigravity : le chat démarre sans demande de connexion.
3. Demander un petit edit : la vue de diff s'ouvre avec le fichier complet avant/après. Reject → le fichier ne change pas et l'agent signale l'échec. Accept → `agy` écrit le fichier.
4. Pendant une revue ouverte, fermer la fenêtre de projet avec le bouton rouge : la revue se ferme et l'agent reçoit `cancelled`.
5. Non-régression : l'agent ACP factice des Préférences et Claude (API key) fonctionnent toujours.

Chaque prompt envoyé à `agy` consomme le quota Antigravity de l'utilisateur : garder les tests courts.

## Éléments initialement prévus plus tard — terminés

- Choix du modèle et du mode ACP (`models`, `modes`, `configOptions`) depuis Settings dans le chat.
- Liste et reprise des sessions ACP avec `session/load` ou `session/resume` selon les capacités annoncées par l'agent.
