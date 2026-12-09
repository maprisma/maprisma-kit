/// Built-in 8-language texts for Ask AI runner, helpers, and model server errors
/// (English template as key, matching `error_strings.dart`).
library;

import '../i18n/i18n.dart' show formatTemplate;

/// Formats a user-facing template containing `{0}`, `{1}`, ... placeholders.
typedef AskMessageFormatter = String Function(String template, List<Object?> values);

/// Returns [template] translated into [language] (falling back to English) with `{0}`, `{1}`
/// replaced by [values].
String askText(String language, String template, [List<Object?> values = const []]) =>
    formatTemplate(askCatalog[_normalize(language)]?[template] ?? template, values);

/// Builds an [AskMessageFormatter] for [language].
AskMessageFormatter askFormatterFor(String language) =>
    (template, values) => askText(language, template, values);

String _normalize(String raw) {
  final base = raw.split(RegExp(r'[-_.@]')).first.toLowerCase();
  return askCatalog.containsKey(base) ? base : 'en';
}

const askTemplates = <String>[
  'No tools: it only reads what {0} sends.',
  'Read-only sandbox, inside a bubblewrap jail that shows it none of your files.',
  'No tools, MCP servers, extensions or project files.',
  'Only its in-memory task list: no files, terminal, web or MCP.',
  'Needs bubblewrap (bwrap) to run jailed.',
  'another Ask is running',
  'unknown helper',
  'not installed',
  'helper not found',
  'bubblewrap (bwrap) is needed for this helper',
  'setsid and prlimit (util-linux) are needed',
  'this helper cannot read the question from stdin',
  'cancelled',
  'no answer in time',
  'the answer is too long',
  'the answer file is not a regular file within the size limit',
  'no answer',
  '{0} gave no answer: {1}',
  'too large',
  'exit {0}',
  'Ollama is not running',
  '{0} is not running',
  'the model server at {0} is not running',
  'port {0} is not your model server: not used',
  '{0} request failed: {1}',
  'invalid reply from {0}',
  '{0} returned HTTP {1}',
  'empty reply from {0}',
  '{0} model at {1}.',
  'llama.cpp is running — no models in {0} yet.',
  'its model folder',
  '{0} at {1}',
  '{0} may pass your question on to other services (for example a cloud model); {1} cannot check this.',
  'Ollama runs this model in the cloud: {0} does not use it.',
  'Ollama at 127.0.0.1:11434; it may pass a question on to a cloud model.',
];

final askCatalog = Map<String, Map<String, String>>.unmodifiable({
  'en': Map<String, String>.unmodifiable({for (final t in askTemplates) t: t}),
  'de': const {
    'No tools: it only reads what {0} sends.': 'Keine Werkzeuge: liest nur, was {0} sendet.',
    'Read-only sandbox, inside a bubblewrap jail that shows it none of your files.':
        'Schreibgeschützte Sandbox in einer Bubblewrap-Umgebung ohne Zugriff auf Ihre Dateien.',
    'No tools, MCP servers, extensions or project files.': 'Keine Werkzeuge, MCP-Server, Erweiterungen oder Projektdateien.',
    'Only its in-memory task list: no files, terminal, web or MCP.':
        'Nur seine Aufgabenliste im Arbeitsspeicher: keine Dateien, kein Terminal, kein Web und kein MCP.',
    'Needs bubblewrap (bwrap) to run jailed.': 'Benötigt bubblewrap (bwrap) für die abgeschottete Ausführung.',
    'another Ask is running': 'eine andere Anfrage läuft bereits',
    'unknown helper': 'unbekannter Helfer',
    'not installed': 'nicht installiert',
    'helper not found': 'Helfer nicht gefunden',
    'bubblewrap (bwrap) is needed for this helper': 'Für diesen Helfer wird bubblewrap (bwrap) benötigt',
    'setsid and prlimit (util-linux) are needed': 'setsid und prlimit (util-linux) werden benötigt',
    'this helper cannot read the question from stdin': 'Dieser Helfer kann die Frage nicht über stdin lesen',
    'cancelled': 'abgebrochen',
    'no answer in time': 'keine Antwort rechtzeitig erhalten',
    'the answer is too long': 'die Antwort ist zu lang',
    'the answer file is not a regular file within the size limit':
        'die Antwortdatei ist keine reguläre Datei innerhalb des Größenlimits',
    'no answer': 'keine Antwort',
    '{0} gave no answer: {1}': '{0} gab keine Antwort: {1}',
    'too large': 'zu groß',
    'exit {0}': 'Exit {0}',
    'Ollama is not running': 'Ollama läuft nicht',
    '{0} is not running': '{0} läuft nicht',
    'the model server at {0} is not running': 'Der Modellserver unter {0} läuft nicht',
    'port {0} is not your model server: not used': 'Port {0} gehört nicht Ihrem Modellserver: nicht verwendet',
    '{0} request failed: {1}': 'Anfrage an {0} fehlgeschlagen: {1}',
    'invalid reply from {0}': 'ungültige Antwort von {0}',
    '{0} returned HTTP {1}': '{0} lieferte HTTP {1}',
    'empty reply from {0}': 'leere Antwort von {0}',
    '{0} model at {1}.': '{0}-Modell unter {1}.',
    'llama.cpp is running — no models in {0} yet.': 'llama.cpp läuft — noch keine Modelle in {0}.',
    'its model folder': 'seinem Modellordner',
    '{0} at {1}': '{0} unter {1}',
    '{0} may pass your question on to other services (for example a cloud model); {1} cannot check this.':
        '{0} kann Ihre Frage an andere Dienste weiterleiten (z. B. ein Cloud-Modell); {1} kann dies nicht prüfen.',
    'Ollama runs this model in the cloud: {0} does not use it.':
        'Ollama führt dieses Modell in der Cloud aus: {0} verwendet es nicht.',
    'Ollama at 127.0.0.1:11434; it may pass a question on to a cloud model.':
        'Ollama unter 127.0.0.1:11434; kann eine Frage an ein Cloud-Modell weiterleiten.',
  },
  'fr': const {
    'No tools: it only reads what {0} sends.': 'Aucun outil : ne lit que ce que {0} envoie.',
    'Read-only sandbox, inside a bubblewrap jail that shows it none of your files.':
        'Bac à sable en lecture seule dans un conteneur bubblewrap sans accès à vos fichiers.',
    'No tools, MCP servers, extensions or project files.': 'Aucun outil, serveur MCP, extension ni fichier de projet.',
    'Only its in-memory task list: no files, terminal, web or MCP.':
        'Uniquement sa liste de tâches en mémoire : aucun fichier, terminal, web ni MCP.',
    'Needs bubblewrap (bwrap) to run jailed.': 'Nécessite bubblewrap (bwrap) pour s’exécuter en isolation.',
    'another Ask is running': 'une autre demande est en cours',
    'unknown helper': 'assistant inconnu',
    'not installed': 'non installé',
    'helper not found': 'assistant introuvable',
    'bubblewrap (bwrap) is needed for this helper': 'bubblewrap (bwrap) est requis pour cet assistant',
    'setsid and prlimit (util-linux) are needed': 'setsid et prlimit (util-linux) sont requis',
    'this helper cannot read the question from stdin': 'cet assistant ne peut pas lire la question depuis stdin',
    'cancelled': 'annulé',
    'no answer in time': 'aucune réponse à temps',
    'the answer is too long': 'la réponse est trop longue',
    'the answer file is not a regular file within the size limit':
        'le fichier de réponse n’est pas un fichier régulier dans la limite de taille',
    'no answer': 'aucune réponse',
    '{0} gave no answer: {1}': '{0} n’a pas répondu : {1}',
    'too large': 'trop volumineux',
    'exit {0}': 'code {0}',
    'Ollama is not running': 'Ollama ne fonctionne pas',
    '{0} is not running': '{0} ne fonctionne pas',
    'the model server at {0} is not running': 'le serveur de modèles sur {0} ne fonctionne pas',
    'port {0} is not your model server: not used': 'le port {0} n’appartient pas à votre serveur de modèles : ignoré',
    '{0} request failed: {1}': 'échec de la requête vers {0} : {1}',
    'invalid reply from {0}': 'réponse invalide de {0}',
    '{0} returned HTTP {1}': '{0} a renvoyé HTTP {1}',
    'empty reply from {0}': 'réponse vide de {0}',
    '{0} model at {1}.': 'Modèle {0} sur {1}.',
    'llama.cpp is running — no models in {0} yet.': 'llama.cpp fonctionne — aucun modèle dans {0} pour le moment.',
    'its model folder': 'son dossier de modèles',
    '{0} at {1}': '{0} sur {1}',
    '{0} may pass your question on to other services (for example a cloud model); {1} cannot check this.':
        '{0} peut transmettre votre question à d’autres services (par exemple un modèle cloud) ; {1} ne peut pas le vérifier.',
    'Ollama runs this model in the cloud: {0} does not use it.':
        'Ollama exécute ce modèle dans le cloud : {0} ne l’utilise pas.',
    'Ollama at 127.0.0.1:11434; it may pass a question on to a cloud model.':
        'Ollama sur 127.0.0.1:11434 ; peut transmettre une question à un modèle cloud.',
  },
  'es': const {
    'No tools: it only reads what {0} sends.': 'Sin herramientas: solo lee lo que envía {0}.',
    'Read-only sandbox, inside a bubblewrap jail that shows it none of your files.':
        'Entorno aislado de solo lectura dentro de bubblewrap sin acceso a tus archivos.',
    'No tools, MCP servers, extensions or project files.': 'Sin herramientas, servidores MCP, extensiones ni archivos de proyecto.',
    'Only its in-memory task list: no files, terminal, web or MCP.':
        'Solo su lista de tareas en memoria: sin archivos, terminal, web ni MCP.',
    'Needs bubblewrap (bwrap) to run jailed.': 'Necesita bubblewrap (bwrap) para ejecutarse aislado.',
    'another Ask is running': 'ya hay otra consulta en curso',
    'unknown helper': 'asistente desconocido',
    'not installed': 'no instalado',
    'helper not found': 'asistente no encontrado',
    'bubblewrap (bwrap) is needed for this helper': 'se necesita bubblewrap (bwrap) para este asistente',
    'setsid and prlimit (util-linux) are needed': 'se necesitan setsid y prlimit (util-linux)',
    'this helper cannot read the question from stdin': 'este asistente no puede leer la pregunta desde stdin',
    'cancelled': 'cancelado',
    'no answer in time': 'no hubo respuesta a tiempo',
    'the answer is too long': 'la respuesta es demasiado larga',
    'the answer file is not a regular file within the size limit':
        'el archivo de respuesta no es un archivo normal dentro del límite de tamaño',
    'no answer': 'sin respuesta',
    '{0} gave no answer: {1}': '{0} no dio respuesta: {1}',
    'too large': 'demasiado grande',
    'exit {0}': 'salida {0}',
    'Ollama is not running': 'Ollama no está en ejecución',
    '{0} is not running': '{0} no está en ejecución',
    'the model server at {0} is not running': 'el servidor de modelos en {0} no está en ejecución',
    'port {0} is not your model server: not used': 'el puerto {0} no pertenece a tu servidor de modelos: no usado',
    '{0} request failed: {1}': 'error en la solicitud a {0}: {1}',
    'invalid reply from {0}': 'respuesta no válida de {0}',
    '{0} returned HTTP {1}': '{0} devolvió HTTP {1}',
    'empty reply from {0}': 'respuesta vacía de {0}',
    '{0} model at {1}.': 'Modelo {0} en {1}.',
    'llama.cpp is running — no models in {0} yet.': 'llama.cpp está en ejecución — aún no hay modelos en {0}.',
    'its model folder': 'su carpeta de modelos',
    '{0} at {1}': '{0} en {1}',
    '{0} may pass your question on to other services (for example a cloud model); {1} cannot check this.':
        '{0} puede reenviar tu pregunta a otros servicios (por ejemplo, un modelo en la nube); {1} no puede comprobarlo.',
    'Ollama runs this model in the cloud: {0} does not use it.':
        'Ollama ejecuta este modelo en la nube: {0} no lo usa.',
    'Ollama at 127.0.0.1:11434; it may pass a question on to a cloud model.':
        'Ollama en 127.0.0.1:11434; puede reenviar una pregunta a un modelo en la nube.',
  },
  'it': const {
    'No tools: it only reads what {0} sends.': 'Nessuno strumento: legge solo ciò che invia {0}.',
    'Read-only sandbox, inside a bubblewrap jail that shows it none of your files.':
        'Sandbox di sola lettura in un ambiente bubblewrap senza accesso ai tuoi file.',
    'No tools, MCP servers, extensions or project files.': 'Nessuno strumento, server MCP, estensione o file di progetto.',
    'Only its in-memory task list: no files, terminal, web or MCP.':
        'Solo la sua lista attività in memoria: nessun file, terminale, web o MCP.',
    'Needs bubblewrap (bwrap) to run jailed.': 'Richiede bubblewrap (bwrap) per l’esecuzione isolata.',
    'another Ask is running': 'un’altra richiesta è già in corso',
    'unknown helper': 'assistente sconosciuto',
    'not installed': 'non installato',
    'helper not found': 'assistente non trovato',
    'bubblewrap (bwrap) is needed for this helper': 'è necessario bubblewrap (bwrap) per questo assistente',
    'setsid and prlimit (util-linux) are needed': 'sono necessari setsid e prlimit (util-linux)',
    'this helper cannot read the question from stdin': 'questo assistente non può leggere la domanda da stdin',
    'cancelled': 'annullato',
    'no answer in time': 'nessuna risposta in tempo',
    'the answer is too long': 'la risposta è troppo lunga',
    'the answer file is not a regular file within the size limit':
        'il file di risposta non è un file regolare entro il limite di dimensione',
    'no answer': 'nessuna risposta',
    '{0} gave no answer: {1}': '{0} non ha risposto: {1}',
    'too large': 'troppo grande',
    'exit {0}': 'uscita {0}',
    'Ollama is not running': 'Ollama non è in esecuzione',
    '{0} is not running': '{0} non è in esecuzione',
    'the model server at {0} is not running': 'il server di modelli su {0} non è in esecuzione',
    'port {0} is not your model server: not used': 'la porta {0} non appartiene al tuo server di modelli: non usata',
    '{0} request failed: {1}': 'richiesta a {0} non riuscita: {1}',
    'invalid reply from {0}': 'risposta non valida da {0}',
    '{0} returned HTTP {1}': '{0} ha restituito HTTP {1}',
    'empty reply from {0}': 'risposta vuota da {0}',
    '{0} model at {1}.': 'Modello {0} su {1}.',
    'llama.cpp is running — no models in {0} yet.': 'llama.cpp è in esecuzione — nessun modello in {0}.',
    'its model folder': 'la sua cartella dei modelli',
    '{0} at {1}': '{0} su {1}',
    '{0} may pass your question on to other services (for example a cloud model); {1} cannot check this.':
        '{0} potrebbe inoltrare la tua domanda ad altri servizi (ad esempio un modello cloud); {1} non può verificarlo.',
    'Ollama runs this model in the cloud: {0} does not use it.':
        'Ollama esegue questo modello nel cloud: {0} non lo usa.',
    'Ollama at 127.0.0.1:11434; it may pass a question on to a cloud model.':
        'Ollama su 127.0.0.1:11434; potrebbe inoltrare una domanda a un modello cloud.',
  },
  'pt': const {
    'No tools: it only reads what {0} sends.': 'Sem ferramentas: lê apenas o que {0} envia.',
    'Read-only sandbox, inside a bubblewrap jail that shows it none of your files.':
        'Sandbox somente leitura em um isolamento bubblewrap sem acesso aos seus arquivos.',
    'No tools, MCP servers, extensions or project files.': 'Sem ferramentas, servidores MCP, extensões ou arquivos de projeto.',
    'Only its in-memory task list: no files, terminal, web or MCP.':
        'Apenas sua lista de tarefas em memória: sem arquivos, terminal, web ou MCP.',
    'Needs bubblewrap (bwrap) to run jailed.': 'Precisa do bubblewrap (bwrap) para executar isolado.',
    'another Ask is running': 'outra consulta já está em andamento',
    'unknown helper': 'assistente desconhecido',
    'not installed': 'não instalado',
    'helper not found': 'assistente não encontrado',
    'bubblewrap (bwrap) is needed for this helper': 'bubblewrap (bwrap) é necessário para este assistente',
    'setsid and prlimit (util-linux) are needed': 'setsid e prlimit (util-linux) são necessários',
    'this helper cannot read the question from stdin': 'este assistente não pode ler a pergunta por stdin',
    'cancelled': 'cancelado',
    'no answer in time': 'sem resposta a tempo',
    'the answer is too long': 'a resposta é longa demais',
    'the answer file is not a regular file within the size limit':
        'o arquivo de resposta não é um arquivo regular dentro do limite de tamanho',
    'no answer': 'sem resposta',
    '{0} gave no answer: {1}': '{0} não respondeu: {1}',
    'too large': 'grande demais',
    'exit {0}': 'saída {0}',
    'Ollama is not running': 'O Ollama não está em execução',
    '{0} is not running': '{0} não está em execução',
    'the model server at {0} is not running': 'o servidor de modelos em {0} não está em execução',
    'port {0} is not your model server: not used': 'a porta {0} não é do seu servidor de modelos: não usada',
    '{0} request failed: {1}': 'falha na solicitação para {0}: {1}',
    'invalid reply from {0}': 'resposta inválida de {0}',
    '{0} returned HTTP {1}': '{0} retornou HTTP {1}',
    'empty reply from {0}': 'resposta vazia de {0}',
    '{0} model at {1}.': 'Modelo {0} em {1}.',
    'llama.cpp is running — no models in {0} yet.': 'llama.cpp está em execução — ainda não há modelos em {0}.',
    'its model folder': 'sua pasta de modelos',
    '{0} at {1}': '{0} em {1}',
    '{0} may pass your question on to other services (for example a cloud model); {1} cannot check this.':
        '{0} pode encaminhar sua pergunta a outros serviços (por exemplo, um modelo na nuvem); {1} não pode verificar isso.',
    'Ollama runs this model in the cloud: {0} does not use it.':
        'O Ollama executa este modelo na nuvem: {0} não o usa.',
    'Ollama at 127.0.0.1:11434; it may pass a question on to a cloud model.':
        'Ollama em 127.0.0.1:11434; pode encaminhar uma pergunta a um modelo na nuvem.',
  },
  'nl': const {
    'No tools: it only reads what {0} sends.': 'Geen hulpmiddelen: leest alleen wat {0} verstuurt.',
    'Read-only sandbox, inside a bubblewrap jail that shows it none of your files.':
        'Alleen-lezen sandbox in een bubblewrap-omgeving zonder toegang tot je bestanden.',
    'No tools, MCP servers, extensions or project files.': 'Geen hulpmiddelen, MCP-servers, extensies of projectbestanden.',
    'Only its in-memory task list: no files, terminal, web or MCP.':
        'Alleen de takenlijst in het geheugen: geen bestanden, terminal, web of MCP.',
    'Needs bubblewrap (bwrap) to run jailed.': 'Vereist bubblewrap (bwrap) voor geïsoleerde uitvoering.',
    'another Ask is running': 'er loopt al een andere vraag',
    'unknown helper': 'onbekende helper',
    'not installed': 'niet geïnstalleerd',
    'helper not found': 'helper niet gevonden',
    'bubblewrap (bwrap) is needed for this helper': 'bubblewrap (bwrap) is nodig voor deze helper',
    'setsid and prlimit (util-linux) are needed': 'setsid en prlimit (util-linux) zijn nodig',
    'this helper cannot read the question from stdin': 'deze helper kan de vraag niet via stdin lezen',
    'cancelled': 'geannuleerd',
    'no answer in time': 'geen antwoord op tijd',
    'the answer is too long': 'het antwoord is te lang',
    'the answer file is not a regular file within the size limit':
        'het antwoordbestand is geen normaal bestand binnen de groottelimiet',
    'no answer': 'geen antwoord',
    '{0} gave no answer: {1}': '{0} gaf geen antwoord: {1}',
    'too large': 'te groot',
    'exit {0}': 'exit {0}',
    'Ollama is not running': 'Ollama draait niet',
    '{0} is not running': '{0} draait niet',
    'the model server at {0} is not running': 'de modelserver op {0} draait niet',
    'port {0} is not your model server: not used': 'poort {0} is niet van je modelserver: niet gebruikt',
    '{0} request failed: {1}': 'aanvraag naar {0} mislukt: {1}',
    'invalid reply from {0}': 'ongeldig antwoord van {0}',
    '{0} returned HTTP {1}': '{0} gaf HTTP {1} terug',
    'empty reply from {0}': 'leeg antwoord van {0}',
    '{0} model at {1}.': '{0}-model op {1}.',
    'llama.cpp is running — no models in {0} yet.': 'llama.cpp draait — nog geen modellen in {0}.',
    'its model folder': 'de modelmap',
    '{0} at {1}': '{0} op {1}',
    '{0} may pass your question on to other services (for example a cloud model); {1} cannot check this.':
        '{0} kan je vraag doorsturen naar andere diensten (bijvoorbeeld een cloudmodel); {1} kan dit niet controleren.',
    'Ollama runs this model in the cloud: {0} does not use it.':
        'Ollama draait dit model in de cloud: {0} gebruikt het niet.',
    'Ollama at 127.0.0.1:11434; it may pass a question on to a cloud model.':
        'Ollama op 127.0.0.1:11434; kan een vraag doorsturen naar een cloudmodel.',
  },
  'pl': const {
    'No tools: it only reads what {0} sends.': 'Bez narzędzi: czyta tylko to, co wysyła {0}.',
    'Read-only sandbox, inside a bubblewrap jail that shows it none of your files.':
        'Piaskownica tylko do odczytu w środowisku bubblewrap bez dostępu do Twoich plików.',
    'No tools, MCP servers, extensions or project files.': 'Bez narzędzi, serwerów MCP, rozszerzeń i plików projektu.',
    'Only its in-memory task list: no files, terminal, web or MCP.':
        'Tylko lista zadań w pamięci: bez plików, terminala, sieci i MCP.',
    'Needs bubblewrap (bwrap) to run jailed.': 'Wymaga bubblewrap (bwrap) do izolowanego uruchomienia.',
    'another Ask is running': 'inne zapytanie już trwa',
    'unknown helper': 'nieznany asystent',
    'not installed': 'nie zainstalowano',
    'helper not found': 'nie znaleziono asystenta',
    'bubblewrap (bwrap) is needed for this helper': 'dla tego asystenta wymagany jest bubblewrap (bwrap)',
    'setsid and prlimit (util-linux) are needed': 'wymagane są setsid i prlimit (util-linux)',
    'this helper cannot read the question from stdin': 'ten asystent nie może odczytać pytania ze stdin',
    'cancelled': 'anulowano',
    'no answer in time': 'brak odpowiedzi na czas',
    'the answer is too long': 'odpowiedź jest za długa',
    'the answer file is not a regular file within the size limit':
        'plik odpowiedzi nie jest zwykłym plikiem w limicie rozmiaru',
    'no answer': 'brak odpowiedzi',
    '{0} gave no answer: {1}': '{0} nie udzielił odpowiedzi: {1}',
    'too large': 'za duże',
    'exit {0}': 'kod {0}',
    'Ollama is not running': 'Ollama nie działa',
    '{0} is not running': '{0} nie działa',
    'the model server at {0} is not running': 'serwer modeli pod adresem {0} nie działa',
    'port {0} is not your model server: not used': 'port {0} nie należy do Twojego serwera modeli: nie użyto',
    '{0} request failed: {1}': 'żądanie do {0} nie powiodło się: {1}',
    'invalid reply from {0}': 'nieprawidłowa odpowiedź od {0}',
    '{0} returned HTTP {1}': '{0} zwrócił HTTP {1}',
    'empty reply from {0}': 'pusta odpowiedź od {0}',
    '{0} model at {1}.': 'Model {0} pod adresem {1}.',
    'llama.cpp is running — no models in {0} yet.': 'llama.cpp działa — brak jeszcze modeli w {0}.',
    'its model folder': 'jego folderze modeli',
    '{0} at {1}': '{0} pod adresem {1}',
    '{0} may pass your question on to other services (for example a cloud model); {1} cannot check this.':
        '{0} może przekazać Twoje pytanie innym usługom (np. modelowi w chmurze); {1} nie może tego sprawdzić.',
    'Ollama runs this model in the cloud: {0} does not use it.':
        'Ollama uruchamia ten model w chmurze: {0} go nie używa.',
    'Ollama at 127.0.0.1:11434; it may pass a question on to a cloud model.':
        'Ollama pod adresem 127.0.0.1:11434; może przekazać pytanie do modelu w chmurze.',
  },
});
