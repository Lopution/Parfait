/// Provider composition for ugoira metadata, media transport, and export.
/// The ugoira domain owns animated-media resources; pages own playback views.
/// See `backend/images.md`.
library;

export 'ugoira_export_controller.dart'
    show
        UgoiraExportController,
        UgoiraExportPhase,
        UgoiraExportTaskState,
        ugoiraExportControllerProvider;
export 'ugoira_repository_providers.dart'
    show ugoiraGifEncoderFactoryProvider, ugoiraRepositoryProvider;
