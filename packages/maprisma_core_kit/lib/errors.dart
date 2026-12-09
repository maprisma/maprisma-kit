/// `MaprismaError`, `MaprismaErrorLike`, `describeError` (8 languages) and the private
/// `ErrorLog` (`errors.log`, size-bounded, one rotation).
library;

export 'src/errors/error_log.dart';
export 'src/errors/error_strings.dart' show errorCatalog, errorTemplates;
export 'src/errors/errors.dart';
