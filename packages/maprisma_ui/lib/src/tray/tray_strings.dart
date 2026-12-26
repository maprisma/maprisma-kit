/// Built-in 8-language strings for Windows tray icon & autostart settings.
library;

import 'package:flutter/widgets.dart';

/// Resolves localized strings for [WindowsTraySettingsSection] and [WindowsTraySettingsItems].
final class TrayStrings {
  const TrayStrings(this.language);

  final String language;

  /// Picks an explicit [language] override, or falls back to the active [BuildContext] locale, or `'en'`.
  factory TrayStrings.of(BuildContext context, {String? language}) {
    final code = _normalize(language ?? Localizations.maybeLocaleOf(context)?.languageCode);
    return TrayStrings(code);
  }

  static String _normalize(String? raw) {
    if (raw == null || raw.isEmpty) return 'en';
    final base = raw.split(RegExp(r'[-_.]')).first.toLowerCase();
    return _catalog.containsKey(base) ? base : 'en';
  }

  String tr(String key) => _catalog[language]?[key] ?? _en[key] ?? key;
}

const _en = <String, String>{
  'Tray icon': 'Tray icon',
  'Permanent tray icon': 'Permanent tray icon',
  'Keep the app icon in the system tray when the window is closed.':
      'Keep the app icon in the system tray when the window is closed.',
  'Autostart as tray icon': 'Autostart as tray icon',
  'Start silently in the system tray when signing in to Windows.':
      'Start silently in the system tray when signing in to Windows.',
  'Could not update the tray setting.': 'Could not update the tray setting.',
  'Open': 'Open',
  'Quit': 'Quit',
};

const _de = <String, String>{
  'Tray icon': 'Infobereich',
  'Permanent tray icon': 'Dauerhaftes Infobereich-Symbol',
  'Keep the app icon in the system tray when the window is closed.':
      'App-Symbol beim Schließen des Fensters im Infobereich behalten.',
  'Autostart as tray icon': 'Autostart als Infobereich-Symbol',
  'Start silently in the system tray when signing in to Windows.':
      'Bei der Windows-Anmeldung direkt minimiert im Infobereich starten.',
  'Could not update the tray setting.': 'Infobereich-Einstellung konnte nicht geändert werden.',
  'Open': 'Öffnen',
  'Quit': 'Beenden',
};

const _fr = <String, String>{
  'Tray icon': 'Icône de barre d’état',
  'Permanent tray icon': 'Icône permanente dans la barre d’état',
  'Keep the app icon in the system tray when the window is closed.':
      'Conserver l’icône dans la zone de notification à la fermeture de la fenêtre.',
  'Autostart as tray icon': 'Démarrage automatique en barre d’état',
  'Start silently in the system tray when signing in to Windows.':
      'Démarrer discrètement dans la zone de notification à l’ouverture de session Windows.',
  'Could not update the tray setting.': 'Impossible de mettre à jour le paramètre de la barre d’état.',
  'Open': 'Ouvrir',
  'Quit': 'Quitter',
};

const _es = <String, String>{
  'Tray icon': 'Icono en la bandeja',
  'Permanent tray icon': 'Icono permanente en la bandeja',
  'Keep the app icon in the system tray when the window is closed.':
      'Mantener el icono de la aplicación en la bandeja del sistema al cerrar la ventana.',
  'Autostart as tray icon': 'Inicio automático como icono en la bandeja',
  'Start silently in the system tray when signing in to Windows.':
      'Iniciar en segundo plano en la bandeja del sistema al iniciar sesión en Windows.',
  'Could not update the tray setting.': 'No se pudo actualizar la configuración de la bandeja.',
  'Open': 'Abrir',
  'Quit': 'Salir',
};

const _it = <String, String>{
  'Tray icon': 'Icona di sistema',
  'Permanent tray icon': 'Icona permanente nell’area di notifica',
  'Keep the app icon in the system tray when the window is closed.':
      'Mantieni l’icona dell’app nell’area di notifica alla chiusura della finestra.',
  'Autostart as tray icon': 'Avvio automatico come icona di sistema',
  'Start silently in the system tray when signing in to Windows.':
      'Avvia silenziosamente nell’area di notifica all’accesso a Windows.',
  'Could not update the tray setting.': 'Impossibile aggiornare l’impostazione dell’area di notifica.',
  'Open': 'Apri',
  'Quit': 'Esci',
};

const _pt = <String, String>{
  'Tray icon': 'Ícone na bandeja',
  'Permanent tray icon': 'Ícone permanente na bandeja',
  'Keep the app icon in the system tray when the window is closed.':
      'Manter o ícone do aplicativo na área de notificação ao fechar a janela.',
  'Autostart as tray icon': 'Iniciar automaticamente na bandeja',
  'Start silently in the system tray when signing in to Windows.':
      'Iniciar silenciosamente na área de notificação ao entrar no Windows.',
  'Could not update the tray setting.': 'Não foi possível atualizar a configuração da bandeja.',
  'Open': 'Abrir',
  'Quit': 'Sair',
};

const _nl = <String, String>{
  'Tray icon': 'Systeemvakpictogram',
  'Permanent tray icon': 'Permanent systeemvakpictogram',
  'Keep the app icon in the system tray when the window is closed.':
      'Houd het app-pictogram in het systeemvak wanneer het venster wordt gesloten.',
  'Autostart as tray icon': 'Automatisch starten als systeemvakpictogram',
  'Start silently in the system tray when signing in to Windows.':
      'Start stil in het systeemvak bij het aanmelden bij Windows.',
  'Could not update the tray setting.': 'Kan de systeemvakinstelling niet bijwerken.',
  'Open': 'Openen',
  'Quit': 'Afsluiten',
};

const _pl = <String, String>{
  'Tray icon': 'Ikona w zasobniku',
  'Permanent tray icon': 'Stała ikona w zasobniku',
  'Keep the app icon in the system tray when the window is closed.':
      'Zachowaj ikonę aplikacji w zasobniku systemowym po zamknięciu okna.',
  'Autostart as tray icon': 'Autostart jako ikona w zasobniku',
  'Start silently in the system tray when signing in to Windows.':
      'Uruchamiaj w tle w zasobniku systemowym po zalogowaniu do systemu Windows.',
  'Could not update the tray setting.': 'Nie udało się zaktualizować ustawienia zasobnika.',
  'Open': 'Otwórz',
  'Quit': 'Zakończ',
};

const _catalog = <String, Map<String, String>>{
  'en': _en,
  'de': _de,
  'fr': _fr,
  'es': _es,
  'it': _it,
  'pt': _pt,
  'nl': _nl,
  'pl': _pl,
};
