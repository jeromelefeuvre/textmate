# Feature : Antigravity (`agy`) dans le panneau d'agents

Branche : `spike/claude-ide-integration`, comparée à `origin/main` (`f194562c`). État documenté au commit `8e56211f`.
Lire d'abord `CLAUDE.md` (contraintes du fork, build CMake/Ninja, tests).

## Ce qui existe déjà sur la branche

11 commits au-dessus de `origin/main`. Tout le code agent vit dans `Frameworks/AgentBridge`, sauf les préférences et l'intégration à `DocumentWindow`.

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
| `8e56211f` | Revue ACP séquentielle multi-fichiers et confirmation Gemini hors projet |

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
- **Limite Gemini :** l'avertissement concerne uniquement une proposition passée par l'outil MCP TextMate `openDiff`. L'outil natif Gemini CLI `File` écrit directement et contourne le serveur IDE; TextMate ne peut pas intercepter ce chemin avec l'intégration actuelle. Le vrai Gemini CLI n'a pas été testé, car le compte Google gratuit ne le prend plus en charge et l'utilisateur n'a pas de clé API.
- Claude Code par `/ide`, sélection, diffs, ACP factice, onglets, sessions par onglet, restauration du panneau et installation depuis les Préférences ont été validés au cours du travail.
- Chat Anthropic contre la vraie API et Codex n'ont pas été validés manuellement.
- Une compilation a signalé des warnings préexistants dans des fichiers hors de ce changement (tableaux variables C++, API AppKit dépréciée, variable inutilisée). Un warning de capture forte introduit dans la revue ACP a été corrigé; les fichiers ObjC++ modifiés ont ensuite compilé sans ce warning.

### Tests automatisés

La suite `AgentBridge_test` avait précédemment passé avec 35 tests. Le commit `8e56211f` n'a pas été suivi d'une nouvelle exécution complète de cette suite; les vérifications les plus récentes ont été la compilation des fichiers modifiés et les tests manuels ci-dessus.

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
