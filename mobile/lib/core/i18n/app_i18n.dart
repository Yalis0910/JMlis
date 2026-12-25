import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/hybrid_controller.dart';
import '../../data/sources/comic_data_source.dart';
import '../utils/opencc_converter.dart';

class _OpenCcVersionNotifier extends StateNotifier<int> {
  _OpenCcVersionNotifier() : super(OpenCcManager.instance.readyVersion.value) {
    OpenCcManager.instance.readyVersion.addListener(_onReadyChanged);
  }

  void _onReadyChanged() {
    state = OpenCcManager.instance.readyVersion.value;
  }

  @override
  void dispose() {
    OpenCcManager.instance.readyVersion.removeListener(_onReadyChanged);
    super.dispose();
  }
}

final _openCcVersionProvider = StateNotifierProvider<_OpenCcVersionNotifier, int>(
  (_) => _OpenCcVersionNotifier(),
);

final appI18nProvider = Provider<AppI18n>((ref) {
  final language = ref.watch(hybridControllerProvider.select((s) => s.settings.language));
  final mode = ref.watch(hybridControllerProvider.select((s) => s.settings.remoteConversionMode));
  final readyVersion = ref.watch(_openCcVersionProvider);
  final convertRemote = switch (mode) {
    RemoteConversionMode.auto => language == AppLanguage.zhHans,
    RemoteConversionMode.always => true,
    RemoteConversionMode.off => false,
  };
  return AppI18n(
    language: language,
    remoteConversionMode: mode,
    convertRemote: convertRemote,
    openCcVersion: readyVersion,
  );
});

class AppI18n {
  final AppLanguage language;
  final RemoteConversionMode remoteConversionMode;
  final bool convertRemote;
  final int openCcVersion;

  const AppI18n({
    required this.language,
    required this.remoteConversionMode,
    required this.convertRemote,
    required this.openCcVersion,
  });

  AppStrings get s => switch (language) {
        AppLanguage.zhHans => _zhHans,
        AppLanguage.zhHant => _zhHant,
        AppLanguage.en => _en,
      };

  /// 按当前设置对 JM 服务端动态文本执行繁转简。
  String td(String raw) {
    if (!convertRemote || raw.isEmpty) return raw;
    return OpenCcManager.instance.convert(raw);
  }

  String fmt(String template, Map<String, Object?> vars) {
    var out = template;
    vars.forEach((key, value) {
      out = out.replaceAll('{$key}', '${value ?? ''}');
    });
    return out;
  }

  String categoryLabel(String value, String rawLabel) {
    final map = switch (language) {
      AppLanguage.zhHans => _catZhHans,
      AppLanguage.zhHant => _catZhHant,
      AppLanguage.en => _catEn,
    };
    return map[value] ?? td(rawLabel);
  }

  String subCategoryLabel(String slug, String rawName) {
    final map = switch (language) {
      AppLanguage.zhHans => _subCatZhHans,
      AppLanguage.zhHant => _subCatZhHant,
      AppLanguage.en => _subCatEn,
    };
    return map[slug] ?? td(rawName);
  }

  static const _catZhHans = <String, String>{
    '0': '全部',
    'doujin': '同人',
    'single': '单行本',
    'short': '短篇',
    'hanman': '韩漫',
    'meiman': 'English / 美漫',
    'another': '其他',
    'another_cosplay': 'Cosplay',
    '3D': '3D',
    '禁漫漢化組': '禁漫汉化组',
  };

  static const _catZhHant = <String, String>{
    '0': '全部',
    'doujin': '同人',
    'single': '單行本',
    'short': '短篇',
    'hanman': '韓漫',
    'meiman': 'English / 美漫',
    'another': '其他',
    'another_cosplay': 'Cosplay',
    '3D': '3D',
    '禁漫漢化組': '禁漫漢化組',
  };

  static const _catEn = <String, String>{
    '0': 'All',
    'doujin': 'Doujin',
    'single': 'Tankobon',
    'short': 'Short',
    'hanman': 'Korean',
    'meiman': 'English Manga',
    'another': 'Other',
    'another_cosplay': 'Cosplay',
    '3D': '3D',
    '禁漫漢化組': 'JM Fansub',
  };

  static const _subCatZhHans = <String, String>{
    'chinese': '汉化',
    'japanese': '日语',
    'CG': 'CG',
    'no_mosaic': '去码',
    'coloring': '上色',
    'youth': '青年',
    'other': '其他',
    '3d': '3D',
    'cosplay': 'Cosplay',
    'irodori': 'IRODORI',
    'fakku': 'FAKKU',
    '18scan': '18scan',
    'manhwa': 'Manhwa',
    'comic': 'Comic',
  };

  static const _subCatZhHant = <String, String>{
    'chinese': '漢化',
    'japanese': '日語',
    'CG': 'CG',
    'no_mosaic': '去碼',
    'coloring': '上色',
    'youth': '青年',
    'other': '其他',
    '3d': '3D',
    'cosplay': 'Cosplay',
    'irodori': 'IRODORI',
    'fakku': 'FAKKU',
    '18scan': '18scan',
    'manhwa': 'Manhwa',
    'comic': 'Comic',
  };

  static const _subCatEn = <String, String>{
    'chinese': 'Chinese',
    'japanese': 'Japanese',
    'CG': 'CG',
    'no_mosaic': 'Uncensored',
    'coloring': 'Colored',
    'youth': 'Seinen',
    'other': 'Other',
    '3d': '3D',
    'cosplay': 'Cosplay',
    'irodori': 'IRODORI',
    'fakku': 'FAKKU',
    '18scan': '18scan',
    'manhwa': 'Manhwa',
    'comic': 'Comic',
  };
}

class AppStrings {
  final String tabHome;
  final String tabExplore;
  final String tabLibrary;
  final String tabSettings;

  // Common
  final String ok;
  final String cancel;
  final String close;
  final String done;
  final String save;
  final String create;
  final String delete;
  final String retry;
  final String reload;
  final String clearAll;
  final String add;
  final String back;
  final String selectPlaceholder;
  final String prevPage;
  final String nextPage;
  final String jump;
  final String pageNumberTpl;
  final String loadFailedTpl;
  final String featuredComic;
  final String anonymousReader;
  final String anonymous;
  final String spoiler;
  final String emptyComment;
  final String viewAlbumTpl;
  final String reply;
  final String previewCover;
  final String blurCover;
  final String resume;
  final String login;
  final String loginSheetTitle;
  final String loginChannelLan;
  final String loginChannelDirect;
  final String loginChannelTpl;
  final String usernameOrEmail;
  final String password;
  final String rememberCredentials;
  final String rememberCredentialsHint;
  final String enterCredentials;

  // Home
  final String modeLan;
  final String modeDirect;
  final String modeDesktopSync;
  final String homeTitle;
  final String homeFeaturedTpl;
  final String homeSubtitle;
  final String homeSearchHint;
  final String continueReading;
  final String pageShortTpl;
  final String viewMore;
  final String sectionSwipeHintTpl;
  final String latestUpdates;

  // Section list
  final String fallbackCategoryTitle;
  final String totalWorksTpl;
  final String noMoreOnPage;
  final String emptyCategory;

  // Explore
  final String exploreTitle;
  final String exploreTabRanking;
  final String exploreTabFilter;
  final String exploreTabWeek;
  final String exploreTabForum;
  final String rankDay;
  final String rankWeek;
  final String rankMonth;
  final String rankAll;
  final String rankLikes;
  final String rankLatest;
  final String searchTypeAll;
  final String searchTypeAuthor;
  final String searchTypeTag;
  final String searchTypeWork;
  final String searchTypeActor;
  final String timeAll;
  final String timeToday;
  final String timeWeek;
  final String timeMonth;
  final String orderMostViewed;
  final String orderMostLiked;
  final String orderLatest;
  final String orderPages;
  final String orderRating;
  final String orderComments;
  final String orderViewShort;
  final String orderLikeShort;
  final String exploreSearchHint;
  final String directAlbumJumpTpl;
  final String missingAlbumBannerTpl;
  final String allSubCategories;
  final String tagBlocksTitle;
  final String tagBlocksDefaultTitle;
  final String officialHotTagsTitle;
  final String directFilterTip;
  final String selectWeekIssue;
  final String weekIssueTpl;
  final String exploreEmptyResults;
  final String exploreBlockedAllTpl;
  final String searchShortQueryEmpty;
  final String rankingCosplayTimeEmpty;

  // Detail
  final String chooseCloudFolder;
  final String defaultCloudFolder;
  final String manageCloudFav;
  final String moveToOtherCloudFolder;
  final String removeFav;
  final String chooseTargetCloudFolder;
  final String favOpFailed;
  final String chooseOfflineFolderTitle;
  final String chooseOfflineFolderHint;
  final String uncategorizedDefault;
  final String uncategorized;
  final String queuedTitle;
  final String alreadyQueuedTitle;
  final String queuedBodyTpl;
  final String alreadyQueuedBody;
  final String serverDlCreated;
  final String serverDlCreatedBodyTpl;
  final String serverDlStartedBody;
  final String serverDlCreateFailed;
  final String newShelfTitle;
  final String enterShelfName;
  final String createAndJoin;
  final String renameFolder;
  final String deleteFolder;
  final String renameShelfTitle;
  final String enterNewName;
  final String addToLocalShelf;
  final String newPlus;
  final String noShelvesHint;
  final String worksCountTpl;
  final String readShelvesFailed;
  final String selectCacheChapterTitle;
  final String chapterLabelTpl;
  final String dlComicTitle;
  final String dlStatusActiveTpl;
  final String dlStatusPausedTpl;
  final String dlStatusWithServer;
  final String dlStatusDirect;
  final String pausePhoneDl;
  final String resumePhoneDlTpl;
  final String cancelIncompleteDl;
  final String downloadToPhone;
  final String downloadFirstChTpl;
  final String selectChaptersToPhone;
  final String downloadAllToPhoneTpl;
  final String dlServerFolder;
  final String dlServerZip;
  final String dlServerCbz;
  final String dlServerCbzByChapter;
  final String dlServerPdf;
  final String dlServerLongImg;
  final String directCommentUnsupported;
  final String directCommentUnsupportedMsg;
  final String gotIt;
  final String replyToTpl;
  final String postCommentTitle;
  final String commentPlaceholder;
  final String containsSpoiler;
  final String send;
  final String trackOpFailed;
  final String copiedAlbumIdTpl;
  final String copiedIdTpl;
  final String tracking;
  final String track;
  final String viewsCountTpl;
  final String likesCountTpl;
  final String pagesUnitTpl;
  final String pubDateTpl;
  final String authorBadgeTpl;
  final String workBadgeTpl;
  final String actorBadgeTpl;
  final String introTitle;
  final String noIntro;
  final String singleChapterMetaTpl;
  final String multiChapterMetaTpl;
  final String pubTimeTpl;
  final String updateTimeTpl;
  final String relatedComics;
  final String singleChapterCountTpl;
  final String totalChaptersTpl;
  final String viewAll;
  final String reverseOrder;
  final String forwardOrder;
  final String noChapters;
  final String pagesProgressTpl;
  final String downloading;
  final String queued;
  final String paused;
  final String failed;
  final String offlineCached;
  final String singleChapterPageMetaTpl;
  final String lastRead;
  final String collapseChapters;
  final String viewAllChaptersTpl;
  final String allCommentsTpl;
  final String writeComment;
  final String noComments;
  final String downloadBtn;
  final String chaptersDoneBatchTpl;
  final String tabIntro;
  final String tabChaptersTpl;
  final String tabCommentsTpl;
  final String continueReadingPageTpl;
  final String startReadingPagesTpl;
  final String startReading;
  final String favorited;
  final String favorite;
  final String defaultLocalFavShelfName;
  final String localFavBtn;
  final String localFavSavedCountTpl;
  final String localFavAddedHint;
  final String localFavAddedDetailHint;
  final String localFavRemovedHint;
  final String localFavRemovedStillInOthersTpl;

  // Library
  final String libraryTitle;
  final String libTabFav;
  final String libTabShelves;
  final String libTabTrackedCountTpl;
  final String libTabTracked;
  final String libTabBookmarks;
  final String libTabHistory;
  final String libTabLanLib;
  final String libTabDownloads;
  final String newOfflineFolderTitle;
  final String enterFolderName;
  final String deleteOfflineFolderTitle;
  final String deleteOfflineFolderMsgTpl;
  final String moveToFolderTitle;
  final String deleteLocalShelfTitle;
  final String deleteLocalShelfMsgTpl;
  final String chooseOfflineFolderShort;
  final String highSpeedCacheStarted;
  final String alreadyInOfflineQueue;
  final String highSpeedCacheMsgTpl;
  final String alreadyInQueueMsg;
  final String cacheFailed;
  final String localPdfAlertMsg;
  final String lanActionMetaTpl;
  final String cacheToPhoneHighSpeed;
  final String viewOnlineDetail;
  final String readNowSingleTpl;
  final String readChapterIdxTpl;
  final String readChapterNameTpl;
  final String favLoginTitle;
  final String favLoginDesc;
  final String loginNow;
  final String sessionExpiredTitle;
  final String sessionExpiredMessage;
  final String reloginNow;
  final String favOrderTime;
  final String favOrderUpdate;
  final String favLoadFailedTpl;
  final String favEmpty;
  final String clearAllHistoryTitle;
  final String clearAllHistoryMsg;
  final String clear;
  final String emptyHistory;
  final String recentHistoryCountTpl;
  final String historyLocalPrefix;
  final String historyProgressTpl;
  final String chapterShortTpl;
  final String historyChapterProgressTpl;
  final String novelContinueReadingChapterTpl;
  final String novelLastRead;
  final String updateCheckDone;
  final String updateCheckFoundTpl;
  final String updateCheckNoneTpl;
  final String checkFailed;
  final String emptyTrackedHint;
  final String trackedCountTpl;
  final String checking;
  final String checkAllUpdates;
  final String syncCloudTracked;
  final String cloudTrackedTitleTpl;
  final String cloudTrackedEmpty;
  final String cloudTrack;
  final String cloudTracking;
  final String cloudSyncedTpl;
  final String favContentComic;
  final String favContentNovel;
  final String shelfTypeAll;
  final String novelsTitle;
  final String novelTabAll;
  final String novelTabFav;
  final String novelSearchHint;
  final String novelEmpty;
  final String novelEmptyFav;
  final String novelLocalBadge;
  final String novelLoginNeeded;
  final String novelFolderAll;
  final String novelFolderNew;
  final String manageFolders;
  final String cloudFolderManagerTitle;
  final String noCustomCloudFolders;
  final String novelChaptersCountTpl;
  final String novelRelated;
  final String novelComments;
  final String novelStatusEnded;
  final String novelStatusOngoing;
  final String novelToc;
  final String novelPrevChapter;
  final String novelNextChapter;
  final String novelEmptyContent;
  final String cloudFavAddedHint;
  final String cloudFavRemovedHint;
  final String cloudFavMovedHint;
  final String novelSwitchedSimp;
  final String novelSwitchedTrad;
  final String novelLangSimpShort;
  final String novelLangTradShort;
  final String novelCodeTpl;
  final String creatorsTitle;
  final String creatorTabAuthors;
  final String creatorTabWorks;
  final String creatorSearchAuthorHint;
  final String creatorSearchWorkHint;
  final String creatorAllLangs;
  final String creatorAllSources;
  final String creatorSponsors;
  final String creatorWorksCountTpl;
  final String creatorEmptyAuthors;
  final String creatorEmptyWorks;
  final String trackedChapterCountTpl;
  final String editBookmarkNoteTitle;
  final String bookmarkNotePlaceholder;
  final String emptyBookmarksHint;
  final String bookmarkPageTpl;
  final String notePrefixTpl;
  final String filePickerError;
  final String preparingImportTpl;
  final String importingLocalComics;
  final String unsupportedArchiveErrTpl;
  final String cannotGetLocalPathErr;
  final String importSummarySuccessTpl;
  final String importSummaryFailedTpl;
  final String importDone;
  final String importFailed;
  final String importPartial;
  final String exportTitleTpl;
  final String exportDesc;
  final String shareCbz;
  final String shareZip;
  final String saveCbz;
  final String saveZip;
  final String packingArchive;
  final String saveArchiveDialogTitle;
  final String exportSuccess;
  final String exportSavedTpl;
  final String exportFailed;
  final String offlineChaptersPagesTpl;
  final String folderLabelTpl;
  final String moveFolder;
  final String exportArchive;
  final String onlineDetail;
  final String continueOfflinePageTpl;
  final String startOfflineReading;
  final String dlTasksCountTpl;
  final String cachedChaptersCountTpl;
  final String chaptersDownloadingHint;
  final String chapterPagesTapHintTpl;
  final String deleteWholeOfflineTitle;
  final String deleteWholeOfflineMsgTpl;
  final String deleteWholeOfflineBtn;
  final String downloadedBadgeQueueTpl;
  final String downloadedBadgeTpl;
  final String shelfItemsTab;
  final String shelfItemsDesc;
  final String shelfDownloadedDesc;
  final String noShelvesRightTopHint;
  final String emptyShelfHint;
  final String downloadedChip;
  final String allCountTpl;
  final String uncategorizedCountTpl;
  final String orderRecentCached;
  final String orderByTitle;
  final String importZipCbz;
  final String dlQueueHeaderTpl;
  final String clearFinished;
  final String emptyDownloadedAllHint;
  final String emptyDownloadedFolderHint;
  final String lanLibEmpty;
  final String scanServerDir;
  final String lanSearchHint;
  final String formatAll;
  final String formatFolder;
  final String formatZip;
  final String sortLatestScan;
  final String sortBySize;
  final String sortByPages;
  final String sortByTitle;
  final String lanLibNoMatch;
  final String serverDlQueueEmpty;
  final String serverDlMetaTpl;
  final String taskStatusRunningTpl;
  final String taskFetchingChapter;
  final String taskQueuedWaiting;
  final String taskPausedTpl;
  final String taskFailedTpl;
  final String taskCompleted;
  final String taskCancelled;
  final String pause;
  final String resumeAction;
  final String badgePreparing;
  final String badgeDownloadingTpl;
  final String badgeFailed;
  final String badgePaused;
  final String badgeChaptersPagesTpl;

  // Reader
  final String readerNoImagesErr;
  final String readerAutoPaused;
  final String readerAutoScrollOn;
  final String readerAutoFlipOn;
  final String readerModeVerticalBanner;
  final String readerModeLtrBanner;
  final String readerModeRtlBanner;
  final String readerModeDoubleBanner;
  final String readerFirstPageWithPrev;
  final String readerFirstPage;
  final String readerLastPageWithNext;
  final String readerLastPage;
  final String readerThumbsTitleTpl;
  final String readerChaptersTitleTpl;
  final String readerCurrent;
  final String readerBookmarksTitleTpl;
  final String readerBookmarkNoteHintTpl;
  final String readerBookmarkUpdated;
  final String readerBookmarkSavedTpl;
  final String readerUpdate;
  final String readerEmptyBookmarks;
  final String readerSettingsTitle;
  final String readerBackdrop;
  final String readerBgObsidian;
  final String readerBgBlack;
  final String readerBgPaper;
  final String readerDoubleRtl;
  final String readerDoubleCoverOffset;
  final String readerPageGapTpl;
  final String readerAutoSpeedTpl;
  final String readerAutoSpeedSub;
  final String readerViewBookmarks;
  final String readerBookmarksCountUnitTpl;
  final String readerPreloadCount;
  final String readerPreloadSub;
  final String readerDragLockTitle;
  final String readerDragLockSub;
  final String readerSideInsetPortraitTpl;
  final String readerSideInsetLandscapeTpl;
  final String commentBlockedBannerTpl;
  final String commentBlockedReveal;
  final String commentReplyBlockedTpl;
  final String commentBlockActionTitle;
  final String commentBlockReplyActionTitle;
  final String commentBlockActionMessage;
  final String commentBlockContentOption;
  final String commentBlockExtractOption;
  final String commentBlockUserOptionTpl;
  final String commentBlockExtractTitle;
  final String commentBlockExtractHint;
  final String commentBlockAddConfirm;
  final String commentBlockedRehide;
  final String commentBlockedUnblock;
  final String commentBlockedRevealedTpl;
  final String commentBlockAddedHint;
  final String sectionCommentBlock;
  final String commentBlockPlaceholder;
  final String commentBlockEmptyTitle;
  final String commentBlockEmptySub;
  final String commentBlockClearConfirmTitle;
  final String commentBlockClearConfirmMsgTpl;
  final String sectionAppLock;
  final String appLockTitle;
  final String appLockSub;
  final String appLockTimeoutLabel;
  final String appLockTimeoutImmediate;
  final String appLockTimeout30s;
  final String appLockTimeout1m;
  final String appLockTimeout5m;
  final String appLockUnavailableMsg;
  final String appLockPromptReason;
  final String appLockVerifyEnableReason;
  final String appLockVerifyDisableReason;
  final String appLockScreenTitle;
  final String appLockScreenSubtitle;
  final String appLockUnlockBtn;
  final String readerLoadFailed;
  final String readerNextChapterBarTpl;
  final String readerNextChapterRtlTpl;
  final String readerNextChapterLtrTpl;
  final String readerBookmarkToggleRemoved;
  final String readerBookmarkToggleSavedTpl;
  final String readerPrevChapterBtn;
  final String readerTocBtnTpl;
  final String readerNextChapterBtn;
  final String readerModeVertical;
  final String readerModeLtr;
  final String readerModeRtl;
  final String readerModeDouble;
  final String readerImageRetry;

  // Settings
  final String settingsTitle;
  final String checkinAlreadyTitle;
  final String checkinSuccessTitle;
  final String checkinFailedTitle;
  final String pinRequiredTitle;
  final String enterPinUnlock;
  final String pairingSuccessTitle;
  final String connSuccessTitle;
  final String configImportedTitle;
  final String probeResultTitle;
  final String currentEffectiveAddrTpl;
  final String enterLanPinTitle;
  final String lanPinPromptTpl;
  final String enterPinPlaceholder;
  final String unlockAndConnect;
  final String unlockFailedTitle;
  final String pairingConnFailedTitle;
  final String pairingConnFailedMsgTpl;
  final String replaceWithImported;
  final String keepOriginalAddr;
  final String importPairingTitle;
  final String importPairingPlaceholder;
  final String importAndConnect;
  final String invalidFormatTitle;
  final String invalidPairingMsg;
  final String alreadyLatestTitle;
  final String alreadyLatestMsgTpl;
  final String checkUpdateFailedTitle;
  final String cannotOpenBrowserTitle;
  final String manualVisitRepoTpl;
  final String statusProbing;
  final String statusLanCompactMsTpl;
  final String statusLanCompact;
  final String statusLanFullMsTpl;
  final String statusLanFull;
  final String statusNeedPin;
  final String statusLanUnreachable;
  final String statusDirectCompact;
  final String statusDirectFull;
  final String coinLabelTpl;
  final String channelLanSync;
  final String channelDirectSession;
  final String checkingIn;
  final String dailyCheckin;
  final String dailyCalendar;
  final String logout;
  final String notLoggedInTitle;
  final String notLoggedInDesc;
  final String sectionHybridMode;
  final String prefAuto;
  final String prefLanOnly;
  final String prefDirectOnly;
  final String lanConnectedDesc;
  final String lanPinDesc;
  final String lanUnreachableDesc;
  final String directPinDesc;
  final String directDesc;
  final String sectionLanAddress;
  final String connectedLatencyTpl;
  final String connectedNoLatency;
  final String addressLabel;
  final String tokenLabel;
  final String tokenPlaceholder;
  final String probingConnection;
  final String saveAndProbe;
  final String scanPairingQr;
  final String scanPairingQrSub;
  final String pastePairingUri;
  final String pastePairingUriSub;
  final String desktopLanPairingTitle;
  final String desktopLanPairingConnectedHint;
  final String desktopLanPairingOfflineHint;
  final String desktopProbeLocalhostBtn;
  final String desktopCopyPairingUri;
  final String desktopPairingCopied;
  final String desktopRefreshQr;
  final String desktopLanAddressesLabel;
  final String statusHostSharingCompact;
  final String statusDesktopSyncCompact;
  final String statusDesktopSyncCompactMsTpl;
  final String statusDesktopSyncFull;
  final String statusDesktopSyncFullMsTpl;
  final String desktopSyncConnectedDesc;
  final String desktopLanHostSectionTitle;
  final String desktopLanHostToggleTitle;
  final String desktopLanHostRunningSubTpl;
  final String desktopLanHostStoppedSub;
  final String desktopLanHostRunningHint;
  final String desktopLanHostStoppedHint;
  final String desktopLanHostFirewallTip;
  final String desktopLanHostPortLabel;
  final String desktopLanHostPinLabel;
  final String desktopLanHostPinPlaceholder;
  final String desktopLanHostApplyBtn;
  final String desktopLanHostSharedCountTpl;
  final String desktopLanHostLastSyncTpl;
  final String desktopExternalLanSectionTitle;
  final String desktopLanHostPortInvalidMsg;
  final String desktopStorageSectionTitle;
  final String offlineDirTitle;
  final String offlineDirBadgeDefault;
  final String offlineDirBadgeCustom;
  final String offlineDirDefaultFallback;
  final String offlineDirStatsTpl;
  final String offlineDirEmptySub;
  final String offlineDirChangeBtn;
  final String offlineDirOpenBtn;
  final String offlineDirResetBtn;
  final String offlineDirPickerTitle;
  final String offlineDirConfirmTitle;
  final String offlineDirResetConfirmTitle;
  final String offlineDirConfirmMsgTpl;
  final String offlineDirMigrateAndSwitch;
  final String offlineDirSwitchOnly;
  final String offlineDirMigratingTitle;
  final String offlineDirMigratingSub;
  final String offlineDirMigratedDoneTpl;
  final String offlineDirMigratedCleanupWarnTpl;
  final String offlineDirSwitchedDoneTpl;
  final String offlineDirSameNotice;
  final String offlineDirActiveDownloadsErr;
  final String offlineDirNestedPathErr;
  final String offlineDirInvalidTargetErr;
  final String offlineDirOpenFailed;
  final String customHiddenCoverTitle;
  final String customHiddenCoverDefaultSub;
  final String customHiddenCoverCustomSub;
  final String customHiddenCoverPickBtn;
  final String customHiddenCoverResetBtn;
  final String customHiddenCoverPickerTitle;
  final String customHiddenCoverSaved;
  final String customHiddenCoverCleared;
  final String customHiddenCoverInvalidErr;
  final String sectionAppProxy;
  final String enableAppProxy;
  final String proxyOnSubTpl;
  final String proxyReadyOffSub;
  final String proxyIncompleteSub;
  final String incompleteConfigTitle;
  final String incompleteProxyMsg;
  final String proxyAddressLabel;
  final String usernameLabel;
  final String optionalNoAuth;
  final String passwordLabel;
  final String optionalAutoEscape;
  final String testingProxy;
  final String testProxyConn;
  final String cannotTestTitle;
  final String cannotTestProxyMsg;
  final String testPassTitle;
  final String testFailTitle;
  final String saveProxyConfig;
  final String invalidProxyTitle;
  final String invalidProxyMsg;
  final String proxySavedTitle;
  final String proxySavedOnMsgTpl;
  final String proxySavedOffMsg;
  final String proxyFooterNote;
  final String sectionDirectDomains;
  final String directApiDomainsLabel;
  final String directImageDomainsLabel;
  final String probeDirectDomainsBtn;
  final String probingDirectDomainsBtn;
  final String resetDirectDomainsBtn;
  final String pinFastestNodes;
  final String pinNode;
  final String primaryNodeBadge;
  final String nodeUnreachable;
  final String directDomainsNote;
  final String refreshOfficialDomainsBtn;
  final String addCustomDomainBtn;
  final String customDomainInputTitle;
  final String customDomainInputHint;
  final String customDomainTag;
  final String customDomainAdded;
  final String customDomainRemoved;
  final String customDomainInvalid;
  final String mediaCacheSectionTitle;
  final String mediaCacheStatsTpl;
  final String mediaCacheEmpty;
  final String clearMediaCacheBtn;
  final String clearMediaCacheDone;
  final String sectionBlockedTags;
  final String blockedTagsPlaceholder;
  final String blockedPlaceholderTag;
  final String blockedPlaceholderAuthor;
  final String blockedPlaceholderTitle;
  final String blockedTagsEmpty;
  final String blockedScopeAll;
  final String blockedScopeTag;
  final String blockedScopeAuthor;
  final String blockedScopeTitle;
  final String blockedScopeTagShort;
  final String blockedScopeAuthorShort;
  final String blockedScopeTitleShort;
  final String blockedExact;
  final String blockedMatchExactLabel;
  final String blockedMatchContainsLabel;
  final String blockedComposerHint;
  final String blockedRuleCountTpl;
  final String blockedEditRuleTitleTpl;
  final String blockedEditRuleDesc;
  final String blockedDeleteRule;
  final String blockedClearConfirmTitle;
  final String blockedClearConfirmMsgTpl;
  final String blockedEmptyTitle;
  final String blockedEmptySub;
  final String blockedClearAll;
  final String blockedEnrichLabel;
  final String blockedEnrichDesc;
  final String blockedSyntaxHint;
  final String tagsBlockOption;
  final String tagsBlockOptionDesc;
  final String tagsBlockAddedTpl;
  final String tagsBlockRemovedTpl;
  final String albumBlockedBannerTitleTpl;
  final String albumBlockedBannerDesc;
  final String albumBlockedReveal;
  final String albumQuickBlock;
  final String albumQuickBlockTitle;
  final String albumQuickBlockAuthors;
  final String albumQuickBlockTags;
  final String sectionLocalFavoriteTags;
  final String localFavoriteTagsPlaceholder;
  final String localFavoriteTagsEmpty;
  final String localFavCountTpl;
  final String localFavEmptyTitle;
  final String localFavEmptySub;
  final String tagsPanelTitle;
  final String tagsCloudSection;
  final String tagsLocalSection;
  final String tagsCloudBadgeTpl;
  final String tagsLocalBadgeTpl;
  final String tagsManage;
  final String tagsRefresh;
  final String tagsLoginHint;
  final String tagsGoLogin;
  final String tagsCloudEmpty;
  final String tagsLocalEmpty;
  final String tagsAddPlaceholder;
  final String tagsCopyToLocal;
  final String tagsCopyToCloud;
  final String tagsCollectTag;
  final String tagsCollectedTag;
  final String tagsSheetTitleTpl;
  final String tagsCloudOption;
  final String tagsCloudOptionDesc;
  final String tagsLocalOption;
  final String tagsLocalOptionDesc;
  final String tagsSearchThisTag;
  final String tagsToastCloudAdded;
  final String tagsToastCloudRemoved;
  final String tagsToastLocalAdded;
  final String tagsToastLocalRemoved;
  final String sectionAppearanceAndAbout;
  final String settingsTabAccount;
  final String settingsTabBlacklist;
  final String settingsTabAppearance;
  final String settingsTabLan;
  final String settingsTabProxy;
  final String sectionUpdatesAndAbout;
  final String sectionInterfaceSettings;
  final String sectionReaderDefaults;
  final String languageTitle;
  final String langZhHans;
  final String langZhHant;
  final String langEn;
  final String remoteConvTitle;
  final String remoteConvSub;
  final String remoteConvAuto;
  final String remoteConvAlways;
  final String remoteConvOff;
  final String themeTitle;
  final String themeSystem;
  final String themeLight;
  final String themeDark;
  final String coverPrivacyTitle;
  final String coverPrivacySub;
  final String coverShow;
  final String coverBlur;
  final String coverHide;
  final String gridColumnsTitle;
  final String gridColumnsSub;
  final String gridColumnsAuto;
  final String gridColumns2;
  final String gridColumns3;
  final String gridColumns4;
  final String defaultReaderModeTitle;
  final String readerPreloadTitle;
  final String readerPreloadSettingsSub;
  final String autoCheckUpdatesTitle;
  final String autoCheckUpdatesSub;
  final String checkAppUpdateTitle;
  final String checkingUpdatesSub;
  final String newVersionFoundSubTpl;
  final String checkUpdateIdleSub;
  final String newVersionBadge;
  final String aboutSubtitleTpl;
  final String starBtn;
  final String dailyCalendarFallback;
  final String dailyStreakTpl;
  final String dailyProgressTpl;
  final String daily3DaysTpl;
  final String daily7DaysTpl;
  final String dailyBonusChar;
  final String dailyCheckedToday;
  final String dailyCheckinNow;

  // QR Scanner & Update Sheet
  final String qrTitle;
  final String qrHint;
  final String qrInvalid;
  final String qrImageNotFound;
  final String qrImageParseFailed;
  final String qrNoPermissionTitle;
  final String qrUnsupportedTitle;
  final String qrFailedTitle;
  final String qrNoPermissionMsg;
  final String qrUnsupportedMsg;
  final String qrAnalyzing;
  final String qrPickFromAlbum;
  final String updateCachedReady;
  final String updatePartialKeptTpl;
  final String updateResuming;
  final String updateDownloadingFromGh;
  final String updateContinueDownload;
  final String updateRetryWaitTpl;
  final String updateDownloadedOpening;
  final String updateFailedKeptTpl;
  final String updateCopiedLink;
  final String updateFoundTitleTpl;
  final String updateVersionMetaTpl;
  final String updatePublishedAtTpl;
  final String updateEmptyBody;
  final String updateProgressPctTpl;
  final String updateProgress;
  final String updateKeptPctTpl;
  final String updateKeptProgress;
  final String updateCancelDownload;
  final String updateOpeningInstaller;
  final String updateInstallNow;
  final String updateResumePctTpl;
  final String updateResume;
  final String updateDownloadAndInstall;
  final String updateGoGithub;
  final String updateOpenInBrowser;
  final String updateIgnoreVersion;
  final String desktopSectionTitle;
  final String desktopHotkeyTitle;
  final String desktopHotkeySub;
  final String desktopHotkeyDialogTitle;
  final String desktopHotkeyDialogHint;
  final String desktopHotkeyNeedMod;
  final String desktopHotkeyResetDefault;
  final String desktopHotkeySaveFailed;
  final String desktopMinimizeToTrayTitle;
  final String desktopMinimizeToTraySub;
  final String desktopAlwaysOnTopTitle;
  final String desktopAlwaysOnTopSub;
  final String desktopResetWindowTitle;
  final String desktopResetWindowSub;
  final String desktopResetWindowDone;
  final String desktopOpenFolder;
  final String desktopDownloadUpdate;
  final String desktopQuickSearchTip;
  final String desktopPrivacyTip;
  final String desktopPinTip;
  final String desktopMinimizeTip;
  final String desktopMaximizeTip;
  final String desktopRestoreTip;
  final String desktopCloseTip;
  final String desktopTrayShowHide;
  final String desktopTrayQuit;
  final String gridColumns5;
  final String gridColumns6;

  const AppStrings({
    required this.tabHome,
    required this.tabExplore,
    required this.tabLibrary,
    required this.tabSettings,
    required this.ok,
    required this.cancel,
    required this.close,
    required this.done,
    required this.save,
    required this.create,
    required this.delete,
    required this.retry,
    required this.reload,
    required this.clearAll,
    required this.add,
    required this.back,
    required this.selectPlaceholder,
    required this.prevPage,
    required this.nextPage,
    required this.jump,
    required this.pageNumberTpl,
    required this.loadFailedTpl,
    required this.featuredComic,
    required this.anonymousReader,
    required this.anonymous,
    required this.spoiler,
    required this.emptyComment,
    required this.viewAlbumTpl,
    required this.reply,
    required this.previewCover,
    required this.blurCover,
    required this.resume,
    required this.login,
    required this.loginSheetTitle,
    required this.loginChannelLan,
    required this.loginChannelDirect,
    required this.loginChannelTpl,
    required this.usernameOrEmail,
    required this.password,
    required this.rememberCredentials,
    required this.rememberCredentialsHint,
    required this.enterCredentials,
    required this.modeLan,
    required this.modeDirect,
    required this.modeDesktopSync,
    required this.homeTitle,
    required this.homeFeaturedTpl,
    required this.homeSubtitle,
    required this.homeSearchHint,
    required this.continueReading,
    required this.pageShortTpl,
    required this.viewMore,
    required this.sectionSwipeHintTpl,
    required this.latestUpdates,
    required this.fallbackCategoryTitle,
    required this.totalWorksTpl,
    required this.noMoreOnPage,
    required this.emptyCategory,
    required this.exploreTitle,
    required this.exploreTabRanking,
    required this.exploreTabFilter,
    required this.exploreTabWeek,
    required this.exploreTabForum,
    required this.rankDay,
    required this.rankWeek,
    required this.rankMonth,
    required this.rankAll,
    required this.rankLikes,
    required this.rankLatest,
    required this.searchTypeAll,
    required this.searchTypeAuthor,
    required this.searchTypeTag,
    required this.searchTypeWork,
    required this.searchTypeActor,
    required this.timeAll,
    required this.timeToday,
    required this.timeWeek,
    required this.timeMonth,
    required this.orderMostViewed,
    required this.orderMostLiked,
    required this.orderLatest,
    required this.orderPages,
    required this.orderRating,
    required this.orderComments,
    required this.orderViewShort,
    required this.orderLikeShort,
    required this.exploreSearchHint,
    required this.directAlbumJumpTpl,
    required this.missingAlbumBannerTpl,
    required this.allSubCategories,
    required this.tagBlocksTitle,
    required this.tagBlocksDefaultTitle,
    required this.officialHotTagsTitle,
    required this.directFilterTip,
    required this.selectWeekIssue,
    required this.weekIssueTpl,
    required this.exploreEmptyResults,
    required this.exploreBlockedAllTpl,
    required this.searchShortQueryEmpty,
    required this.rankingCosplayTimeEmpty,
    required this.chooseCloudFolder,
    required this.defaultCloudFolder,
    required this.manageCloudFav,
    required this.moveToOtherCloudFolder,
    required this.removeFav,
    required this.chooseTargetCloudFolder,
    required this.favOpFailed,
    required this.chooseOfflineFolderTitle,
    required this.chooseOfflineFolderHint,
    required this.uncategorizedDefault,
    required this.uncategorized,
    required this.queuedTitle,
    required this.alreadyQueuedTitle,
    required this.queuedBodyTpl,
    required this.alreadyQueuedBody,
    required this.serverDlCreated,
    required this.serverDlCreatedBodyTpl,
    required this.serverDlStartedBody,
    required this.serverDlCreateFailed,
    required this.newShelfTitle,
    required this.enterShelfName,
    required this.createAndJoin,
    required this.renameFolder,
    required this.deleteFolder,
    required this.renameShelfTitle,
    required this.enterNewName,
    required this.addToLocalShelf,
    required this.newPlus,
    required this.noShelvesHint,
    required this.worksCountTpl,
    required this.readShelvesFailed,
    required this.selectCacheChapterTitle,
    required this.chapterLabelTpl,
    required this.dlComicTitle,
    required this.dlStatusActiveTpl,
    required this.dlStatusPausedTpl,
    required this.dlStatusWithServer,
    required this.dlStatusDirect,
    required this.pausePhoneDl,
    required this.resumePhoneDlTpl,
    required this.cancelIncompleteDl,
    required this.downloadToPhone,
    required this.downloadFirstChTpl,
    required this.selectChaptersToPhone,
    required this.downloadAllToPhoneTpl,
    required this.dlServerFolder,
    required this.dlServerZip,
    required this.dlServerCbz,
    required this.dlServerCbzByChapter,
    required this.dlServerPdf,
    required this.dlServerLongImg,
    required this.directCommentUnsupported,
    required this.directCommentUnsupportedMsg,
    required this.gotIt,
    required this.replyToTpl,
    required this.postCommentTitle,
    required this.commentPlaceholder,
    required this.containsSpoiler,
    required this.send,
    required this.trackOpFailed,
    required this.copiedAlbumIdTpl,
    required this.copiedIdTpl,
    required this.tracking,
    required this.track,
    required this.viewsCountTpl,
    required this.likesCountTpl,
    required this.pagesUnitTpl,
    required this.pubDateTpl,
    required this.authorBadgeTpl,
    required this.workBadgeTpl,
    required this.actorBadgeTpl,
    required this.introTitle,
    required this.noIntro,
    required this.singleChapterMetaTpl,
    required this.multiChapterMetaTpl,
    required this.pubTimeTpl,
    required this.updateTimeTpl,
    required this.relatedComics,
    required this.singleChapterCountTpl,
    required this.totalChaptersTpl,
    required this.viewAll,
    required this.reverseOrder,
    required this.forwardOrder,
    required this.noChapters,
    required this.pagesProgressTpl,
    required this.downloading,
    required this.queued,
    required this.paused,
    required this.failed,
    required this.offlineCached,
    required this.singleChapterPageMetaTpl,
    required this.lastRead,
    required this.collapseChapters,
    required this.viewAllChaptersTpl,
    required this.allCommentsTpl,
    required this.writeComment,
    required this.noComments,
    required this.downloadBtn,
    required this.chaptersDoneBatchTpl,
    required this.tabIntro,
    required this.tabChaptersTpl,
    required this.tabCommentsTpl,
    required this.continueReadingPageTpl,
    required this.startReadingPagesTpl,
    required this.startReading,
    required this.favorited,
    required this.favorite,
    required this.defaultLocalFavShelfName,
    required this.localFavBtn,
    required this.localFavSavedCountTpl,
    required this.localFavAddedHint,
    required this.localFavAddedDetailHint,
    required this.localFavRemovedHint,
    required this.localFavRemovedStillInOthersTpl,
    required this.libraryTitle,
    required this.libTabFav,
    required this.libTabShelves,
    required this.libTabTrackedCountTpl,
    required this.libTabTracked,
    required this.libTabBookmarks,
    required this.libTabHistory,
    required this.libTabLanLib,
    required this.libTabDownloads,
    required this.newOfflineFolderTitle,
    required this.enterFolderName,
    required this.deleteOfflineFolderTitle,
    required this.deleteOfflineFolderMsgTpl,
    required this.moveToFolderTitle,
    required this.deleteLocalShelfTitle,
    required this.deleteLocalShelfMsgTpl,
    required this.chooseOfflineFolderShort,
    required this.highSpeedCacheStarted,
    required this.alreadyInOfflineQueue,
    required this.highSpeedCacheMsgTpl,
    required this.alreadyInQueueMsg,
    required this.cacheFailed,
    required this.localPdfAlertMsg,
    required this.lanActionMetaTpl,
    required this.cacheToPhoneHighSpeed,
    required this.viewOnlineDetail,
    required this.readNowSingleTpl,
    required this.readChapterIdxTpl,
    required this.readChapterNameTpl,
    required this.favLoginTitle,
    required this.favLoginDesc,
    required this.loginNow,
    required this.sessionExpiredTitle,
    required this.sessionExpiredMessage,
    required this.reloginNow,
    required this.favOrderTime,
    required this.favOrderUpdate,
    required this.favLoadFailedTpl,
    required this.favEmpty,
    required this.clearAllHistoryTitle,
    required this.clearAllHistoryMsg,
    required this.clear,
    required this.emptyHistory,
    required this.recentHistoryCountTpl,
    required this.historyLocalPrefix,
    required this.historyProgressTpl,
    required this.chapterShortTpl,
    required this.historyChapterProgressTpl,
    required this.novelContinueReadingChapterTpl,
    required this.novelLastRead,
    required this.updateCheckDone,
    required this.updateCheckFoundTpl,
    required this.updateCheckNoneTpl,
    required this.checkFailed,
    required this.emptyTrackedHint,
    required this.trackedCountTpl,
    required this.checking,
    required this.checkAllUpdates,
    required this.syncCloudTracked,
    required this.cloudTrackedTitleTpl,
    required this.cloudTrackedEmpty,
    required this.cloudTrack,
    required this.cloudTracking,
    required this.cloudSyncedTpl,
    required this.favContentComic,
    required this.favContentNovel,
    required this.shelfTypeAll,
    required this.novelsTitle,
    required this.novelTabAll,
    required this.novelTabFav,
    required this.novelSearchHint,
    required this.novelEmpty,
    required this.novelEmptyFav,
    required this.novelLocalBadge,
    required this.novelLoginNeeded,
    required this.novelFolderAll,
    required this.novelFolderNew,
    required this.manageFolders,
    required this.cloudFolderManagerTitle,
    required this.noCustomCloudFolders,
    required this.novelChaptersCountTpl,
    required this.novelRelated,
    required this.novelComments,
    required this.novelStatusEnded,
    required this.novelStatusOngoing,
    required this.novelToc,
    required this.novelPrevChapter,
    required this.novelNextChapter,
    required this.novelEmptyContent,
    required this.cloudFavAddedHint,
    required this.cloudFavRemovedHint,
    required this.cloudFavMovedHint,
    required this.novelSwitchedSimp,
    required this.novelSwitchedTrad,
    required this.novelLangSimpShort,
    required this.novelLangTradShort,
    required this.novelCodeTpl,
    required this.creatorsTitle,
    required this.creatorTabAuthors,
    required this.creatorTabWorks,
    required this.creatorSearchAuthorHint,
    required this.creatorSearchWorkHint,
    required this.creatorAllLangs,
    required this.creatorAllSources,
    required this.creatorSponsors,
    required this.creatorWorksCountTpl,
    required this.creatorEmptyAuthors,
    required this.creatorEmptyWorks,
    required this.trackedChapterCountTpl,
    required this.editBookmarkNoteTitle,
    required this.bookmarkNotePlaceholder,
    required this.emptyBookmarksHint,
    required this.bookmarkPageTpl,
    required this.notePrefixTpl,
    required this.filePickerError,
    required this.preparingImportTpl,
    required this.importingLocalComics,
    required this.unsupportedArchiveErrTpl,
    required this.cannotGetLocalPathErr,
    required this.importSummarySuccessTpl,
    required this.importSummaryFailedTpl,
    required this.importDone,
    required this.importFailed,
    required this.importPartial,
    required this.exportTitleTpl,
    required this.exportDesc,
    required this.shareCbz,
    required this.shareZip,
    required this.saveCbz,
    required this.saveZip,
    required this.packingArchive,
    required this.saveArchiveDialogTitle,
    required this.exportSuccess,
    required this.exportSavedTpl,
    required this.exportFailed,
    required this.offlineChaptersPagesTpl,
    required this.folderLabelTpl,
    required this.moveFolder,
    required this.exportArchive,
    required this.onlineDetail,
    required this.continueOfflinePageTpl,
    required this.startOfflineReading,
    required this.dlTasksCountTpl,
    required this.cachedChaptersCountTpl,
    required this.chaptersDownloadingHint,
    required this.chapterPagesTapHintTpl,
    required this.deleteWholeOfflineTitle,
    required this.deleteWholeOfflineMsgTpl,
    required this.deleteWholeOfflineBtn,
    required this.downloadedBadgeQueueTpl,
    required this.downloadedBadgeTpl,
    required this.shelfItemsTab,
    required this.shelfItemsDesc,
    required this.shelfDownloadedDesc,
    required this.noShelvesRightTopHint,
    required this.emptyShelfHint,
    required this.downloadedChip,
    required this.allCountTpl,
    required this.uncategorizedCountTpl,
    required this.orderRecentCached,
    required this.orderByTitle,
    required this.importZipCbz,
    required this.dlQueueHeaderTpl,
    required this.clearFinished,
    required this.emptyDownloadedAllHint,
    required this.emptyDownloadedFolderHint,
    required this.lanLibEmpty,
    required this.scanServerDir,
    required this.lanSearchHint,
    required this.formatAll,
    required this.formatFolder,
    required this.formatZip,
    required this.sortLatestScan,
    required this.sortBySize,
    required this.sortByPages,
    required this.sortByTitle,
    required this.lanLibNoMatch,
    required this.serverDlQueueEmpty,
    required this.serverDlMetaTpl,
    required this.taskStatusRunningTpl,
    required this.taskFetchingChapter,
    required this.taskQueuedWaiting,
    required this.taskPausedTpl,
    required this.taskFailedTpl,
    required this.taskCompleted,
    required this.taskCancelled,
    required this.pause,
    required this.resumeAction,
    required this.badgePreparing,
    required this.badgeDownloadingTpl,
    required this.badgeFailed,
    required this.badgePaused,
    required this.badgeChaptersPagesTpl,
    required this.readerNoImagesErr,
    required this.readerAutoPaused,
    required this.readerAutoScrollOn,
    required this.readerAutoFlipOn,
    required this.readerModeVerticalBanner,
    required this.readerModeLtrBanner,
    required this.readerModeRtlBanner,
    required this.readerModeDoubleBanner,
    required this.readerFirstPageWithPrev,
    required this.readerFirstPage,
    required this.readerLastPageWithNext,
    required this.readerLastPage,
    required this.readerThumbsTitleTpl,
    required this.readerChaptersTitleTpl,
    required this.readerCurrent,
    required this.readerBookmarksTitleTpl,
    required this.readerBookmarkNoteHintTpl,
    required this.readerBookmarkUpdated,
    required this.readerBookmarkSavedTpl,
    required this.readerUpdate,
    required this.readerEmptyBookmarks,
    required this.readerSettingsTitle,
    required this.readerBackdrop,
    required this.readerBgObsidian,
    required this.readerBgBlack,
    required this.readerBgPaper,
    required this.readerDoubleRtl,
    required this.readerDoubleCoverOffset,
    required this.readerPageGapTpl,
    required this.readerAutoSpeedTpl,
    required this.readerAutoSpeedSub,
    required this.readerViewBookmarks,
    required this.readerBookmarksCountUnitTpl,
    required this.readerPreloadCount,
    required this.readerPreloadSub,
    required this.readerDragLockTitle,
    required this.readerDragLockSub,
    required this.readerSideInsetPortraitTpl,
    required this.readerSideInsetLandscapeTpl,
    required this.commentBlockedBannerTpl,
    required this.commentBlockedReveal,
    required this.commentReplyBlockedTpl,
    required this.commentBlockActionTitle,
    required this.commentBlockReplyActionTitle,
    required this.commentBlockActionMessage,
    required this.commentBlockContentOption,
    required this.commentBlockExtractOption,
    required this.commentBlockUserOptionTpl,
    required this.commentBlockExtractTitle,
    required this.commentBlockExtractHint,
    required this.commentBlockAddConfirm,
    required this.commentBlockedRehide,
    required this.commentBlockedUnblock,
    required this.commentBlockedRevealedTpl,
    required this.commentBlockAddedHint,
    required this.sectionCommentBlock,
    required this.commentBlockPlaceholder,
    required this.commentBlockEmptyTitle,
    required this.commentBlockEmptySub,
    required this.commentBlockClearConfirmTitle,
    required this.commentBlockClearConfirmMsgTpl,
    required this.sectionAppLock,
    required this.appLockTitle,
    required this.appLockSub,
    required this.appLockTimeoutLabel,
    required this.appLockTimeoutImmediate,
    required this.appLockTimeout30s,
    required this.appLockTimeout1m,
    required this.appLockTimeout5m,
    required this.appLockUnavailableMsg,
    required this.appLockPromptReason,
    required this.appLockVerifyEnableReason,
    required this.appLockVerifyDisableReason,
    required this.appLockScreenTitle,
    required this.appLockScreenSubtitle,
    required this.appLockUnlockBtn,
    required this.readerLoadFailed,
    required this.readerNextChapterBarTpl,
    required this.readerNextChapterRtlTpl,
    required this.readerNextChapterLtrTpl,
    required this.readerBookmarkToggleRemoved,
    required this.readerBookmarkToggleSavedTpl,
    required this.readerPrevChapterBtn,
    required this.readerTocBtnTpl,
    required this.readerNextChapterBtn,
    required this.readerModeVertical,
    required this.readerModeLtr,
    required this.readerModeRtl,
    required this.readerModeDouble,
    required this.readerImageRetry,
    required this.settingsTitle,
    required this.checkinAlreadyTitle,
    required this.checkinSuccessTitle,
    required this.checkinFailedTitle,
    required this.pinRequiredTitle,
    required this.enterPinUnlock,
    required this.pairingSuccessTitle,
    required this.connSuccessTitle,
    required this.configImportedTitle,
    required this.probeResultTitle,
    required this.currentEffectiveAddrTpl,
    required this.enterLanPinTitle,
    required this.lanPinPromptTpl,
    required this.enterPinPlaceholder,
    required this.unlockAndConnect,
    required this.unlockFailedTitle,
    required this.pairingConnFailedTitle,
    required this.pairingConnFailedMsgTpl,
    required this.replaceWithImported,
    required this.keepOriginalAddr,
    required this.importPairingTitle,
    required this.importPairingPlaceholder,
    required this.importAndConnect,
    required this.invalidFormatTitle,
    required this.invalidPairingMsg,
    required this.alreadyLatestTitle,
    required this.alreadyLatestMsgTpl,
    required this.checkUpdateFailedTitle,
    required this.cannotOpenBrowserTitle,
    required this.manualVisitRepoTpl,
    required this.statusProbing,
    required this.statusLanCompactMsTpl,
    required this.statusLanCompact,
    required this.statusLanFullMsTpl,
    required this.statusLanFull,
    required this.statusNeedPin,
    required this.statusLanUnreachable,
    required this.statusDirectCompact,
    required this.statusDirectFull,
    required this.coinLabelTpl,
    required this.channelLanSync,
    required this.channelDirectSession,
    required this.checkingIn,
    required this.dailyCheckin,
    required this.dailyCalendar,
    required this.logout,
    required this.notLoggedInTitle,
    required this.notLoggedInDesc,
    required this.sectionHybridMode,
    required this.prefAuto,
    required this.prefLanOnly,
    required this.prefDirectOnly,
    required this.lanConnectedDesc,
    required this.lanPinDesc,
    required this.lanUnreachableDesc,
    required this.directPinDesc,
    required this.directDesc,
    required this.sectionLanAddress,
    required this.connectedLatencyTpl,
    required this.connectedNoLatency,
    required this.addressLabel,
    required this.tokenLabel,
    required this.tokenPlaceholder,
    required this.probingConnection,
    required this.saveAndProbe,
    required this.scanPairingQr,
    required this.scanPairingQrSub,
    required this.pastePairingUri,
    required this.pastePairingUriSub,
    required this.desktopLanPairingTitle,
    required this.desktopLanPairingConnectedHint,
    required this.desktopLanPairingOfflineHint,
    required this.desktopProbeLocalhostBtn,
    required this.desktopCopyPairingUri,
    required this.desktopPairingCopied,
    required this.desktopRefreshQr,
    required this.desktopLanAddressesLabel,
    required this.statusHostSharingCompact,
    required this.statusDesktopSyncCompact,
    required this.statusDesktopSyncCompactMsTpl,
    required this.statusDesktopSyncFull,
    required this.statusDesktopSyncFullMsTpl,
    required this.desktopSyncConnectedDesc,
    required this.desktopLanHostSectionTitle,
    required this.desktopLanHostToggleTitle,
    required this.desktopLanHostRunningSubTpl,
    required this.desktopLanHostStoppedSub,
    required this.desktopLanHostRunningHint,
    required this.desktopLanHostStoppedHint,
    required this.desktopLanHostFirewallTip,
    required this.desktopLanHostPortLabel,
    required this.desktopLanHostPinLabel,
    required this.desktopLanHostPinPlaceholder,
    required this.desktopLanHostApplyBtn,
    required this.desktopLanHostSharedCountTpl,
    required this.desktopLanHostLastSyncTpl,
    required this.desktopExternalLanSectionTitle,
    required this.desktopLanHostPortInvalidMsg,
    required this.desktopStorageSectionTitle,
    required this.offlineDirTitle,
    required this.offlineDirBadgeDefault,
    required this.offlineDirBadgeCustom,
    required this.offlineDirDefaultFallback,
    required this.offlineDirStatsTpl,
    required this.offlineDirEmptySub,
    required this.offlineDirChangeBtn,
    required this.offlineDirOpenBtn,
    required this.offlineDirResetBtn,
    required this.offlineDirPickerTitle,
    required this.offlineDirConfirmTitle,
    required this.offlineDirResetConfirmTitle,
    required this.offlineDirConfirmMsgTpl,
    required this.offlineDirMigrateAndSwitch,
    required this.offlineDirSwitchOnly,
    required this.offlineDirMigratingTitle,
    required this.offlineDirMigratingSub,
    required this.offlineDirMigratedDoneTpl,
    required this.offlineDirMigratedCleanupWarnTpl,
    required this.offlineDirSwitchedDoneTpl,
    required this.offlineDirSameNotice,
    required this.offlineDirActiveDownloadsErr,
    required this.offlineDirNestedPathErr,
    required this.offlineDirInvalidTargetErr,
    required this.offlineDirOpenFailed,
    required this.customHiddenCoverTitle,
    required this.customHiddenCoverDefaultSub,
    required this.customHiddenCoverCustomSub,
    required this.customHiddenCoverPickBtn,
    required this.customHiddenCoverResetBtn,
    required this.customHiddenCoverPickerTitle,
    required this.customHiddenCoverSaved,
    required this.customHiddenCoverCleared,
    required this.customHiddenCoverInvalidErr,
    required this.sectionAppProxy,
    required this.enableAppProxy,
    required this.proxyOnSubTpl,
    required this.proxyReadyOffSub,
    required this.proxyIncompleteSub,
    required this.incompleteConfigTitle,
    required this.incompleteProxyMsg,
    required this.proxyAddressLabel,
    required this.usernameLabel,
    required this.optionalNoAuth,
    required this.passwordLabel,
    required this.optionalAutoEscape,
    required this.testingProxy,
    required this.testProxyConn,
    required this.cannotTestTitle,
    required this.cannotTestProxyMsg,
    required this.testPassTitle,
    required this.testFailTitle,
    required this.saveProxyConfig,
    required this.invalidProxyTitle,
    required this.invalidProxyMsg,
    required this.proxySavedTitle,
    required this.proxySavedOnMsgTpl,
    required this.proxySavedOffMsg,
    required this.proxyFooterNote,
    required this.sectionDirectDomains,
    required this.directApiDomainsLabel,
    required this.directImageDomainsLabel,
    required this.probeDirectDomainsBtn,
    required this.probingDirectDomainsBtn,
    required this.resetDirectDomainsBtn,
    required this.pinFastestNodes,
    required this.pinNode,
    required this.primaryNodeBadge,
    required this.nodeUnreachable,
    required this.directDomainsNote,
    required this.refreshOfficialDomainsBtn,
    required this.addCustomDomainBtn,
    required this.customDomainInputTitle,
    required this.customDomainInputHint,
    required this.customDomainTag,
    required this.customDomainAdded,
    required this.customDomainRemoved,
    required this.customDomainInvalid,
    required this.mediaCacheSectionTitle,
    required this.mediaCacheStatsTpl,
    required this.mediaCacheEmpty,
    required this.clearMediaCacheBtn,
    required this.clearMediaCacheDone,
    required this.sectionBlockedTags,
    required this.blockedTagsPlaceholder,
    required this.blockedPlaceholderTag,
    required this.blockedPlaceholderAuthor,
    required this.blockedPlaceholderTitle,
    required this.blockedTagsEmpty,
    required this.blockedScopeAll,
    required this.blockedScopeTag,
    required this.blockedScopeAuthor,
    required this.blockedScopeTitle,
    required this.blockedScopeTagShort,
    required this.blockedScopeAuthorShort,
    required this.blockedScopeTitleShort,
    required this.blockedExact,
    required this.blockedMatchExactLabel,
    required this.blockedMatchContainsLabel,
    required this.blockedComposerHint,
    required this.blockedRuleCountTpl,
    required this.blockedEditRuleTitleTpl,
    required this.blockedEditRuleDesc,
    required this.blockedDeleteRule,
    required this.blockedClearConfirmTitle,
    required this.blockedClearConfirmMsgTpl,
    required this.blockedEmptyTitle,
    required this.blockedEmptySub,
    required this.blockedClearAll,
    required this.blockedEnrichLabel,
    required this.blockedEnrichDesc,
    required this.blockedSyntaxHint,
    required this.tagsBlockOption,
    required this.tagsBlockOptionDesc,
    required this.tagsBlockAddedTpl,
    required this.tagsBlockRemovedTpl,
    required this.albumBlockedBannerTitleTpl,
    required this.albumBlockedBannerDesc,
    required this.albumBlockedReveal,
    required this.albumQuickBlock,
    required this.albumQuickBlockTitle,
    required this.albumQuickBlockAuthors,
    required this.albumQuickBlockTags,
    required this.sectionLocalFavoriteTags,
    required this.localFavoriteTagsPlaceholder,
    required this.localFavoriteTagsEmpty,
    required this.localFavCountTpl,
    required this.localFavEmptyTitle,
    required this.localFavEmptySub,
    required this.tagsPanelTitle,
    required this.tagsCloudSection,
    required this.tagsLocalSection,
    required this.tagsCloudBadgeTpl,
    required this.tagsLocalBadgeTpl,
    required this.tagsManage,
    required this.tagsRefresh,
    required this.tagsLoginHint,
    required this.tagsGoLogin,
    required this.tagsCloudEmpty,
    required this.tagsLocalEmpty,
    required this.tagsAddPlaceholder,
    required this.tagsCopyToLocal,
    required this.tagsCopyToCloud,
    required this.tagsCollectTag,
    required this.tagsCollectedTag,
    required this.tagsSheetTitleTpl,
    required this.tagsCloudOption,
    required this.tagsCloudOptionDesc,
    required this.tagsLocalOption,
    required this.tagsLocalOptionDesc,
    required this.tagsSearchThisTag,
    required this.tagsToastCloudAdded,
    required this.tagsToastCloudRemoved,
    required this.tagsToastLocalAdded,
    required this.tagsToastLocalRemoved,
    required this.sectionAppearanceAndAbout,
    required this.settingsTabAccount,
    required this.settingsTabBlacklist,
    required this.settingsTabAppearance,
    required this.settingsTabLan,
    required this.settingsTabProxy,
    required this.sectionUpdatesAndAbout,
    required this.sectionInterfaceSettings,
    required this.sectionReaderDefaults,
    required this.languageTitle,
    required this.langZhHans,
    required this.langZhHant,
    required this.langEn,
    required this.remoteConvTitle,
    required this.remoteConvSub,
    required this.remoteConvAuto,
    required this.remoteConvAlways,
    required this.remoteConvOff,
    required this.themeTitle,
    required this.themeSystem,
    required this.themeLight,
    required this.themeDark,
    required this.coverPrivacyTitle,
    required this.coverPrivacySub,
    required this.coverShow,
    required this.coverBlur,
    required this.coverHide,
    required this.gridColumnsTitle,
    required this.gridColumnsSub,
    required this.gridColumnsAuto,
    required this.gridColumns2,
    required this.gridColumns3,
    required this.gridColumns4,
    required this.defaultReaderModeTitle,
    required this.readerPreloadTitle,
    required this.readerPreloadSettingsSub,
    required this.autoCheckUpdatesTitle,
    required this.autoCheckUpdatesSub,
    required this.checkAppUpdateTitle,
    required this.checkingUpdatesSub,
    required this.newVersionFoundSubTpl,
    required this.checkUpdateIdleSub,
    required this.newVersionBadge,
    required this.aboutSubtitleTpl,
    required this.starBtn,
    required this.dailyCalendarFallback,
    required this.dailyStreakTpl,
    required this.dailyProgressTpl,
    required this.daily3DaysTpl,
    required this.daily7DaysTpl,
    required this.dailyBonusChar,
    required this.dailyCheckedToday,
    required this.dailyCheckinNow,
    required this.qrTitle,
    required this.qrHint,
    required this.qrInvalid,
    required this.qrImageNotFound,
    required this.qrImageParseFailed,
    required this.qrNoPermissionTitle,
    required this.qrUnsupportedTitle,
    required this.qrFailedTitle,
    required this.qrNoPermissionMsg,
    required this.qrUnsupportedMsg,
    required this.qrAnalyzing,
    required this.qrPickFromAlbum,
    required this.updateCachedReady,
    required this.updatePartialKeptTpl,
    required this.updateResuming,
    required this.updateDownloadingFromGh,
    required this.updateContinueDownload,
    required this.updateRetryWaitTpl,
    required this.updateDownloadedOpening,
    required this.updateFailedKeptTpl,
    required this.updateCopiedLink,
    required this.updateFoundTitleTpl,
    required this.updateVersionMetaTpl,
    required this.updatePublishedAtTpl,
    required this.updateEmptyBody,
    required this.updateProgressPctTpl,
    required this.updateProgress,
    required this.updateKeptPctTpl,
    required this.updateKeptProgress,
    required this.updateCancelDownload,
    required this.updateOpeningInstaller,
    required this.updateInstallNow,
    required this.updateResumePctTpl,
    required this.updateResume,
    required this.updateDownloadAndInstall,
    required this.updateGoGithub,
    required this.updateOpenInBrowser,
    required this.updateIgnoreVersion,
    required this.desktopSectionTitle,
    required this.desktopHotkeyTitle,
    required this.desktopHotkeySub,
    required this.desktopHotkeyDialogTitle,
    required this.desktopHotkeyDialogHint,
    required this.desktopHotkeyNeedMod,
    required this.desktopHotkeyResetDefault,
    required this.desktopHotkeySaveFailed,
    required this.desktopMinimizeToTrayTitle,
    required this.desktopMinimizeToTraySub,
    required this.desktopAlwaysOnTopTitle,
    required this.desktopAlwaysOnTopSub,
    required this.desktopResetWindowTitle,
    required this.desktopResetWindowSub,
    required this.desktopResetWindowDone,
    required this.desktopOpenFolder,
    required this.desktopDownloadUpdate,
    required this.desktopQuickSearchTip,
    required this.desktopPrivacyTip,
    required this.desktopPinTip,
    required this.desktopMinimizeTip,
    required this.desktopMaximizeTip,
    required this.desktopRestoreTip,
    required this.desktopCloseTip,
    required this.desktopTrayShowHide,
    required this.desktopTrayQuit,
    required this.gridColumns5,
    required this.gridColumns6,
  });
}

const AppStrings _zhHans = AppStrings(
  tabHome: '探索',
  tabExplore: '排行',
  tabLibrary: '书架',
  tabSettings: '我的',
  ok: '好',
  cancel: '取消',
  close: '关闭',
  done: '完成',
  save: '保存',
  create: '创建',
  delete: '删除',
  retry: '重试',
  reload: '重新加载',
  clearAll: '清空全部',
  add: '添加',
  back: '返回',
  selectPlaceholder: '请选择',
  prevPage: '上一页',
  nextPage: '下一页',
  jump: '跳转',
  pageNumberTpl: '第 {page} 页',
  loadFailedTpl: '加载失败：{msg}',
  featuredComic: '精选漫画',
  anonymousReader: '匿名读者',
  anonymous: '匿名',
  spoiler: '剧透',
  emptyComment: '（空评论）',
  viewAlbumTpl: '查看 JM{id} →',
  reply: '回复',
  previewCover: '临时预览封面',
  blurCover: '恢复模糊封面',
  resume: '续读',
  login: '登录',
  loginSheetTitle: '登录 JM 账号',
  loginChannelLan: '局域网服务端登录',
  loginChannelDirect: '直连 APP 通道登录',
  loginChannelTpl: '当前通道：{channel}（支持云端收藏与签到）',
  usernameOrEmail: '用户名或邮箱',
  password: '密码',
  rememberCredentials: '记住账号密码',
  rememberCredentialsHint: '加密保存在系统安全存储中，退出登录后免重复填写',
  enterCredentials: '请输入用户名和密码',
  modeLan: '局域网',
  modeDirect: '直连',
  modeDesktopSync: '已连电脑',
  homeTitle: '探索精选画廊',
  homeFeaturedTpl: '当期精选：{title}',
  homeSubtitle: '清透玻璃操作层 · 暖纸实体阅读面',
  homeSearchHint: '搜索漫画名、JM 车号、作者或标签...',
  continueReading: '继续阅读',
  pageShortTpl: '第 {page} 页',
  viewMore: '查看更多',
  sectionSwipeHintTpl: '{count} 部 · 横向滚动',
  latestUpdates: '最新更新',
  fallbackCategoryTitle: '分类作品',
  totalWorksTpl: '共 {count} 部',
  noMoreOnPage: '本页暂无更多作品',
  emptyCategory: '该分类下暂无作品',
  exploreTitle: '排行与分类',
  exploreTabRanking: '排行榜',
  exploreTabFilter: '分类筛选',
  exploreTabWeek: '每周必看',
  exploreTabForum: '讨论区',
  rankDay: '日榜',
  rankWeek: '周榜',
  rankMonth: '月榜',
  rankAll: '总榜',
  rankLikes: '最多爱心',
  rankLatest: '最新',
  searchTypeAll: '全部',
  searchTypeAuthor: '作者',
  searchTypeTag: '标签',
  searchTypeWork: '作品',
  searchTypeActor: '角色',
  timeAll: '全部',
  timeToday: '今天',
  timeWeek: '本周',
  timeMonth: '本月',
  orderMostViewed: '最多观看',
  orderMostLiked: '最多点赞',
  orderLatest: '最新',
  orderPages: '页数',
  orderRating: '评分',
  orderComments: '评论',
  orderViewShort: '观看',
  orderLikeShort: '点赞',
  exploreSearchHint: '搜索漫画名、JM 车号、作者、标签...',
  directAlbumJumpTpl: '直达车号详情：JM{id}',
  missingAlbumBannerTpl: '未找到车号 JM{id} 对应的漫画，已为你展示关键词搜索结果。',
  allSubCategories: '全部子分类',
  tagBlocksTitle: '分类标签区块',
  tagBlocksDefaultTitle: '精选标签',
  officialHotTagsTitle: '官方热搜',
  directFilterTip: '直连模式使用 APP 接口；切换局域网模式可解锁二级子分类与评分/评论排序',
  selectWeekIssue: '选择期数',
  weekIssueTpl: '第{id}期',
  exploreEmptyResults: '暂无符合条件的作品',
  exploreBlockedAllTpl: '当前页 {count} 部作品均已被屏蔽词隐藏',
  searchShortQueryEmpty: 'JM 原站常规搜索需输入至少 2 个字符，单字符仅作者搜索可能命中结果',
  rankingCosplayTimeEmpty: 'JM 上游 Cosplay 分类暂无日/周/月榜数据，请切换「最新」「最多爱心」或「总榜」查看',
  chooseCloudFolder: '选择云端收藏夹',
  defaultCloudFolder: '默认收藏夹 (全部)',
  manageCloudFav: '管理云端收藏',
  moveToOtherCloudFolder: '添加到其他云端文件夹',
  removeFav: '取消收藏',
  chooseTargetCloudFolder: '选择目标云端文件夹',
  favOpFailed: '收藏操作失败',
  chooseOfflineFolderTitle: '保存到哪个本地文件夹',
  chooseOfflineFolderHint: '可在「书架 → 本地书单 → 已下载漫画」随时调整',
  uncategorizedDefault: '未分类（默认）',
  uncategorized: '未分类',
  queuedTitle: '已加入下载队列',
  alreadyQueuedTitle: '已在下载队列中',
  queuedBodyTpl: '已将 {count} 话加入本地离线下载队列，离开此页面仍会在后台持续下载。可在「书架 → 本地书单 → 已下载漫画」查看实时进度。',
  alreadyQueuedBody: '所选章节正在队列或下载中，无需重复添加。',
  serverDlCreated: '已创建下载任务',
  serverDlCreatedBodyTpl: '服务端下载任务 #{id} 已加入队列',
  serverDlStartedBody: '服务端已开始下载',
  serverDlCreateFailed: '创建下载失败',
  newShelfTitle: '新建本地书单',
  enterShelfName: '输入书单名称',
  createAndJoin: '创建并加入',
  renameFolder: '重命名文件夹',
  deleteFolder: '删除文件夹',
  renameShelfTitle: '重命名本地书单',
  enterNewName: '输入新名称',
  addToLocalShelf: '加入本地书单',
  newPlus: '+ 新建',
  noShelvesHint: '暂无本地书单，点击右上角「+ 新建」',
  worksCountTpl: '{count} 部作品',
  readShelvesFailed: '读取书单失败',
  selectCacheChapterTitle: '选择要离线缓存的章节',
  chapterLabelTpl: '第 {index} 话 {name}',
  dlComicTitle: '下载漫画',
  dlStatusActiveTpl: '当前有 {count} 个章节正在后台下载（可在「书架 → 本地书单 → 已下载漫画」查看明细）',
  dlStatusPausedTpl: '当前有 {count} 个章节已暂停或待重试',
  dlStatusWithServer: '可下载到本地离线阅读，或创建局域网服务端下载任务',
  dlStatusDirect: '将解密后的漫画章节下载到本地，支持后台队列与断网阅读',
  pausePhoneDl: '暂停当前本地下载',
  resumePhoneDlTpl: '继续 / 重试本地下载 ({count} 话)',
  cancelIncompleteDl: '取消本作未完成的下载任务',
  downloadToPhone: '下载到本地（离线阅读）',
  downloadFirstChTpl: '下载第 {index} 话到本地',
  selectChaptersToPhone: '选择章节下载到本地',
  downloadAllToPhoneTpl: '下载全部到本地 ({count} 话)',
  dlServerFolder: '下载到局域网服务端 · 图片文件夹',
  dlServerZip: '下载到局域网服务端 · ZIP 压缩包',
  dlServerCbz: '下载到局域网服务端 · CBZ 归档',
  dlServerCbzByChapter: '下载到局域网服务端 · 按章节独立 CBZ',
  dlServerPdf: '下载到局域网服务端 · PDF 文档',
  dlServerLongImg: '下载到局域网服务端 · 长图 PNG',
  directCommentUnsupported: '暂不支持直连发表评论',
  directCommentUnsupportedMsg: '当前处于直连模式，仅支持浏览评论。如需发表评论或回复请切换至局域网服务端模式。',
  gotIt: '知道了',
  replyToTpl: '回复 @{user}',
  postCommentTitle: '发表评论',
  commentPlaceholder: '写下你的评论（需服务端已登录 JM 账号）',
  containsSpoiler: '包含剧透',
  send: '发送',
  trackOpFailed: '追漫操作失败',
  copiedAlbumIdTpl: '已复制车号：{id}',
  copiedIdTpl: '已复制编号：{id}',
  tracking: '追漫中',
  track: '追漫',
  viewsCountTpl: '{count} 阅读',
  likesCountTpl: '{count} 喜欢',
  pagesUnitTpl: '{count} 页',
  pubDateTpl: '发布 {date}',
  authorBadgeTpl: '作者: {name}',
  workBadgeTpl: '原作: {name}',
  actorBadgeTpl: '角色: {name}',
  introTitle: '作品简介',
  noIntro: '暂无简介',
  singleChapterMetaTpl: '单章节 ({pages}P)',
  multiChapterMetaTpl: '共 {count} 话 · {pages}P',
  pubTimeTpl: '发布时间：{date}',
  updateTimeTpl: '更新时间：{date}',
  relatedComics: '相关推荐',
  singleChapterCountTpl: '共 1 话 ({pages}P)',
  totalChaptersTpl: '共 {count} 话',
  viewAll: '查看全部',
  reverseOrder: '倒序',
  forwardOrder: '正序',
  noChapters: '暂无章节',
  pagesProgressTpl: '{done}/{total}页',
  downloading: '下载中',
  queued: '排队中',
  paused: '已暂停',
  failed: '失败',
  offlineCached: '已离线',
  singleChapterPageMetaTpl: '单章节 · 共 {pages}P',
  lastRead: '上次阅读',
  collapseChapters: '收起部分章节',
  viewAllChaptersTpl: '查看全部 ({count} 话)',
  allCommentsTpl: '全部评论 ({count})',
  writeComment: '写评论',
  noComments: '暂无评论',
  downloadBtn: '下载',
  chaptersDoneBatchTpl: '{done}/{total}话',
  tabIntro: '介绍',
  tabChaptersTpl: '目录 ({count})',
  tabCommentsTpl: '评论 ({count})',
  continueReadingPageTpl: '继续阅读 (第{page}页)',
  startReadingPagesTpl: '开始阅读 ({pages}P)',
  startReading: '开始阅读',
  favorited: '已云藏',
  favorite: '云收藏',
  defaultLocalFavShelfName: '本地收藏',
  localFavBtn: '本地',
  localFavSavedCountTpl: '本地·{count}',
  localFavAddedHint: '已加入「本地收藏」（长按可选其他书单）',
  localFavAddedDetailHint: '已加入「本地收藏」（再次点击或长按管理书单）',
  localFavRemovedHint: '已移出「本地收藏」',
  localFavRemovedStillInOthersTpl: '已从默认「本地收藏」移出（仍在其他 {count} 个书单中）',
  libraryTitle: '书架',
  libTabFav: '云端收藏',
  libTabShelves: '本地书单',
  libTabTrackedCountTpl: '追漫 ({count})',
  libTabTracked: '追漫',
  libTabBookmarks: '书签',
  libTabHistory: '阅读历史',
  libTabLanLib: '局域网书库',
  libTabDownloads: '下载队列',
  newOfflineFolderTitle: '新建离线文件夹',
  enterFolderName: '输入文件夹名称',
  deleteOfflineFolderTitle: '删除离线文件夹',
  deleteOfflineFolderMsgTpl: '确定删除「{name}」吗？（文件夹内已下载的漫画会保留并移回「未分类」）',
  moveToFolderTitle: '移动到文件夹',
  deleteLocalShelfTitle: '删除本地书单',
  deleteLocalShelfMsgTpl: '确定删除「{name}」吗？（不会删除已下载的本地漫画文件）',
  chooseOfflineFolderShort: '保存到哪个离线文件夹',
  highSpeedCacheStarted: '已开始高速缓存到本地',
  alreadyInOfflineQueue: '已在离线队列中',
  highSpeedCacheMsgTpl: '已将「{title}」的 {count} 个章节加入离线缓存队列（直走局域网高速传输，可在「本地书单 → 已下载漫画」查看进度）。',
  alreadyInQueueMsg: '该作品章节正在队列或已加入下载任务。',
  cacheFailed: '缓存失败',
  localPdfAlertMsg: '该本地项目为 PDF 文档，请使用系统 PDF 阅读器打开或从服务端导出。',
  lanActionMetaTpl: '{chapters} 话 · {mb} MB',
  cacheToPhoneHighSpeed: '缓存到本地离线（局域网高速）',
  viewOnlineDetail: '查看在线作品详情',
  readNowSingleTpl: '立即阅读 ({label})',
  readChapterIdxTpl: '阅读第 {index} 话',
  readChapterNameTpl: '阅读 · {name}',
  favLoginTitle: '登录后同步云端收藏',
  favLoginDesc: '无论处于局域网还是直连模式，均可直接登录 JM 账号浏览与管理收藏夹。',
  loginNow: '立即登录',
  sessionExpiredTitle: '登录状态已过期',
  sessionExpiredMessage: '登录状态已过期，请重新登录 JM 账号后重试。',
  reloginNow: '重新登录',
  favOrderTime: '收藏时间',
  favOrderUpdate: '更新时间',
  favLoadFailedTpl: '加载收藏失败：{msg}',
  favEmpty: '收藏夹暂无漫画',
  clearAllHistoryTitle: '清空全部阅读历史',
  clearAllHistoryMsg: '确认清空全部阅读历史记录？此操作不可撤销。',
  clear: '清空',
  emptyHistory: '暂无阅读历史',
  recentHistoryCountTpl: '最近阅读 {count} 条',
  historyLocalPrefix: '本地 · ',
  historyProgressTpl: '{prefix}读至第 {page} / {total} 页',
  chapterShortTpl: '第 {chapter} 章',
  historyChapterProgressTpl: '读至第 {chapter} / {total} 章',
  novelContinueReadingChapterTpl: '继续阅读 (第{chapter}章)',
  novelLastRead: '上次读到',
  updateCheckDone: '更新检查完成',
  updateCheckFoundTpl: '已检查 {checked} 部漫画，发现 {updates} 部有新章节！',
  updateCheckNoneTpl: '已检查 {checked} 部漫画，暂无新章节。',
  checkFailed: '检查失败',
  emptyTrackedHint: '暂无追漫追踪\n在任意漫画详情页右上角点击「追漫」，即可在此集中检测新章节',
  trackedCountTpl: '共追踪 {count} 部连载作品',
  checking: '检查中...',
  checkAllUpdates: '检查全部更新',
  syncCloudTracked: '同步云端追漫',
  cloudTrackedTitleTpl: 'JM 账号云端追漫 ({count})',
  cloudTrackedEmpty: '云端暂无连载追踪作品',
  cloudTrack: '云端追更',
  cloudTracking: '云端追更中',
  cloudSyncedTpl: '已同步 {count} 部云端追漫到本地',
  favContentComic: '漫画',
  favContentNovel: '小说',
  shelfTypeAll: '全部',
  novelsTitle: '轻小说',
  novelTabAll: '全部小说',
  novelTabFav: '小说收藏',
  novelSearchHint: '搜索小说标题、作者或关键词...',
  novelEmpty: '暂无符合条件的小说',
  novelEmptyFav: '暂无收藏的小说',
  novelLocalBadge: '小说',
  novelLoginNeeded: '请先登录 JM 账号后管理云端小说收藏',
  novelFolderAll: '全部收藏',
  novelFolderNew: '新建文件夹',
  manageFolders: '管理',
  cloudFolderManagerTitle: '云端收藏夹管理',
  noCustomCloudFolders: '暂无自定义收藏夹，点击右上角新建',
  novelChaptersCountTpl: '章节目录 ({count})',
  novelRelated: '相关小说推荐',
  novelComments: '小说评论',
  novelStatusEnded: '已完结',
  novelStatusOngoing: '连载中',
  novelToc: '章节目录',
  novelPrevChapter: '上一章',
  novelNextChapter: '下一章',
  novelEmptyContent: '本章节暂无正文内容（可能需要登录或购买章节）',
  cloudFavAddedHint: '已加入云端收藏',
  cloudFavRemovedHint: '已取消云端收藏',
  cloudFavMovedHint: '已移至目标云端收藏夹',
  novelSwitchedSimp: '已切换为简体显示',
  novelSwitchedTrad: '已切换为繁体显示',
  novelLangSimpShort: '简',
  novelLangTradShort: '繁',
  novelCodeTpl: 'JM-N{id}',
  creatorsTitle: '创作者',
  creatorTabAuthors: '创作者列表',
  creatorTabWorks: '作品浏览',
  creatorSearchAuthorHint: '搜索创作者名称...',
  creatorSearchWorkHint: '搜索创作者作品...',
  creatorAllLangs: '全部语言',
  creatorAllSources: '全部平台',
  creatorSponsors: '赞助支持平台',
  creatorWorksCountTpl: '作者作品 ({count})',
  creatorEmptyAuthors: '暂无创作者数据',
  creatorEmptyWorks: '暂无创作者作品',
  trackedChapterCountTpl: 'JM{id} · 已记录 {count} 话',
  editBookmarkNoteTitle: '编辑书签备注',
  bookmarkNotePlaceholder: '输入备注说明（留空清除）',
  emptyBookmarksHint: '暂无阅读书签，可在阅读器右上角点击书签图标添加',
  bookmarkPageTpl: '{chapter}第 {page} 页',
  notePrefixTpl: '备注：{note}',
  filePickerError: '无法打开文件选择器',
  preparingImportTpl: '准备导入 {count} 个文件...',
  importingLocalComics: '正在导入本地漫画',
  unsupportedArchiveErrTpl: '{name}：仅支持 .zip / .cbz 格式，暂不支持 .rar / .7z / .pdf',
  cannotGetLocalPathErr: '{name}：无法获取本地文件路径',
  importSummarySuccessTpl: '成功导入 {count} 本（共 {chapters} 话 · {pages} 页）',
  importSummaryFailedTpl: '未导入 ({count})：',
  importDone: '导入完成',
  importFailed: '导入失败',
  importPartial: '部分导入成功',
  exportTitleTpl: '导出「{title}」',
  exportDesc: '采用无压缩快速打包（ZIP_STORED），保留页序与元信息',
  shareCbz: '分享导出 .cbz（漫画归档，推荐）',
  shareZip: '分享导出 .zip（通用压缩包）',
  saveCbz: '保存到本地目录 (.cbz)',
  saveZip: '保存到本地目录 (.zip)',
  packingArchive: '正在打包漫画归档',
  saveArchiveDialogTitle: '保存漫画归档',
  exportSuccess: '导出成功',
  exportSavedTpl: '已保存为 {file}',
  exportFailed: '导出失败',
  offlineChaptersPagesTpl: '{chapters} 话 · {pages} 页',
  folderLabelTpl: '文件夹：{name}',
  moveFolder: '移动文件夹',
  exportArchive: '导出归档',
  onlineDetail: '在线详情',
  continueOfflinePageTpl: '继续离线阅读（第 {page} 页）',
  startOfflineReading: '开始离线阅读',
  dlTasksCountTpl: '下载任务 ({count})',
  cachedChaptersCountTpl: '已缓存章节 ({count})',
  chaptersDownloadingHint: '章节正在下载中，完成后即可点击离线阅读',
  chapterPagesTapHintTpl: '{pages} 页 · 点击离线阅读',
  deleteWholeOfflineTitle: '删除整本离线缓存',
  deleteWholeOfflineMsgTpl: '确定删除「{title}」的所有本地缓存图片吗？',
  deleteWholeOfflineBtn: '删除本作全部离线缓存',
  downloadedBadgeQueueTpl: '已下载 ({count} · 队列{active})',
  downloadedBadgeTpl: '已下载漫画 ({count})',
  shelfItemsTab: '书单条目',
  shelfItemsDesc: '仅保存作品 ID、标题与封面地址，不占用本地存储空间',
  shelfDownloadedDesc: '已下载到本地的漫画，支持文件夹归类、实时进度与断网阅读',
  noShelvesRightTopHint: '暂无书单条目，点击右上角「+ 新建」',
  emptyShelfHint: '该书单暂无作品，可在作品详情页加入本地书单',
  downloadedChip: '已下载',
  allCountTpl: '全部 ({count})',
  uncategorizedCountTpl: '未分类 ({count})',
  orderRecentCached: '最近缓存',
  orderByTitle: '作品名称',
  importZipCbz: '导入 .zip/.cbz',
  dlQueueHeaderTpl: '下载队列 ({count})',
  clearFinished: '清理已完成',
  emptyDownloadedAllHint: '暂无已下载漫画，可在作品详情页点击「下载」，或点击「导入 .zip/.cbz」添加本地归档',
  emptyDownloadedFolderHint: '该文件夹暂无已下载漫画',
  lanLibEmpty: '服务端暂无已下载漫画',
  scanServerDir: '扫描服务端目录',
  lanSearchHint: '筛选局域网书库标题、作者或标签...',
  formatAll: '全部格式',
  formatFolder: '文件夹',
  formatZip: 'ZIP/CBZ',
  sortLatestScan: '最新扫描',
  sortBySize: '按体积',
  sortByPages: '按页数',
  sortByTitle: '按标题',
  lanLibNoMatch: '未找到匹配的局域网书库作品',
  serverDlQueueEmpty: '服务端下载队列为空',
  serverDlMetaTpl: '{status} · {progress}% · {done}/{total} 页',
  taskStatusRunningTpl: '下载中 · {pct}% ({done}/{total}页)',
  taskFetchingChapter: '正在获取章节图片...',
  taskQueuedWaiting: '排队等待中',
  taskPausedTpl: '已暂停 · {done}/{total}页',
  taskFailedTpl: '失败: {err}',
  taskCompleted: '已完成',
  taskCancelled: '已取消',
  pause: '暂停',
  resumeAction: '继续',
  badgePreparing: '准备中',
  badgeDownloadingTpl: '下载 {pct}%',
  badgeFailed: '下载失败',
  badgePaused: '已暂停',
  badgeChaptersPagesTpl: '{chapters}话 · {pages}P',
  readerNoImagesErr: '未获取到章节图片，请检查网络或切换线路后重试',
  readerAutoPaused: '已暂停自动阅读',
  readerAutoScrollOn: '已开启自动滚动',
  readerAutoFlipOn: '已开启定时翻页',
  readerModeVerticalBanner: '条漫模式 · 上下连续滚动',
  readerModeLtrBanner: '左→右模式 · 点击右侧、滑动或按方向键翻下一页',
  readerModeRtlBanner: '日漫模式 · 点击左侧、滑动或按方向键翻下一页',
  readerModeDoubleBanner: '双页模式 · 适合宽屏、平板或横屏跨页阅读',
  readerFirstPageWithPrev: '已到第 1 页 · 可切换上一话',
  readerFirstPage: '已经是第 1 页',
  readerLastPageWithNext: '已到本话末页 · 点击「下一话」继续',
  readerLastPage: '已经是最后一页',
  readerThumbsTitleTpl: '快速跳页 (共 {count} 页)',
  readerChaptersTitleTpl: '章节目录 ({count})',
  readerCurrent: '当前',
  readerBookmarksTitleTpl: '本漫书签 ({count})',
  readerBookmarkNoteHintTpl: '为第 {page} 页添加备注（可选）...',
  readerBookmarkUpdated: '已更新本页书签备注',
  readerBookmarkSavedTpl: '已保存第 {page} 页书签',
  readerUpdate: '更新',
  readerEmptyBookmarks: '暂无书签，可在上方输入备注保存当前页',
  readerSettingsTitle: '阅读器设置',
  readerBackdrop: '画布背景色',
  readerBgObsidian: '深海',
  readerBgBlack: '纯黑',
  readerBgPaper: '暖纸',
  readerDoubleRtl: '双页日漫方向 (右→左)',
  readerDoubleCoverOffset: '双页封面单独成页',
  readerPageGapTpl: '条漫页间距 ({gap}px)',
  readerAutoSpeedTpl: '自动阅读速度 ({speed})',
  readerAutoSpeedSub: '条漫自动滚动 / 单双页定时翻页',
  readerViewBookmarks: '查看本漫书签与备注',
  readerBookmarksCountUnitTpl: '{count} 条',
  readerPreloadCount: '预加载张数',
  readerPreloadSub: '阅读时后台提前解密后续页面',
  readerDragLockTitle: '拖拽区域锁定',
  readerDragLockSub: '放大后限制在边界内并锁定单轴拖动，避免拖偏画面',
  readerSideInsetPortraitTpl: '竖屏 / 窄窗左右留白 ({pct}%)',
  readerSideInsetLandscapeTpl: '横屏 / 宽窗左右留白 ({pct}%)',
  commentBlockedBannerTpl: '已屏蔽评论（命中：{keyword}）',
  commentBlockedReveal: '临时查看',
  commentReplyBlockedTpl: '已屏蔽 1 条回复（命中：{keyword}），点击查看',
  commentBlockActionTitle: '屏蔽评论',
  commentBlockReplyActionTitle: '屏蔽回复',
  commentBlockActionMessage: '屏蔽后，该内容及其他相同或相似的刷屏广告将自动折叠。',
  commentBlockContentOption: '屏蔽此内容（含相同刷屏）',
  commentBlockExtractOption: '提取关键词屏蔽…',
  commentBlockUserOptionTpl: '屏蔽该用户（{user}）',
  commentBlockExtractTitle: '编辑屏蔽关键词',
  commentBlockExtractHint: '可保留广告词、链接或微信号，屏蔽同类刷屏',
  commentBlockAddConfirm: '添加屏蔽',
  commentBlockedRehide: '重新折叠',
  commentBlockedUnblock: '取消屏蔽',
  commentBlockedRevealedTpl: '已临时展开 · 命中：{keyword}',
  commentBlockAddedHint: '已屏蔽并折叠相同刷屏',
  sectionCommentBlock: '评论关键词屏蔽',
  commentBlockPlaceholder: '输入剧透、广告或不想看到的关键词...',
  commentBlockEmptyTitle: '暂未设置评论屏蔽词',
  commentBlockEmptySub: '命中的评论与楼中楼回复将自动折叠；也可在评论区直接点击屏蔽刷屏广告',
  commentBlockClearConfirmTitle: '清空评论屏蔽词',
  commentBlockClearConfirmMsgTpl: '确认清空全部 {count} 个评论屏蔽词吗？',
  sectionAppLock: '隐私与安全锁',
  appLockTitle: '生物识别 App 锁',
  appLockSub: '启用后冷启动及从后台返回超时需验证指纹 / 面容或锁屏密码',
  appLockTimeoutLabel: '后台自动锁定',
  appLockTimeoutImmediate: '立即',
  appLockTimeout30s: '30秒',
  appLockTimeout1m: '1分钟',
  appLockTimeout5m: '5分钟',
  appLockUnavailableMsg: '当前设备未启用指纹、面容或锁屏密码，无法开启 App 锁',
  appLockPromptReason: '验证身份以解锁 JMlis',
  appLockVerifyEnableReason: '验证身份以开启生物识别 App 锁',
  appLockVerifyDisableReason: '验证身份以关闭生物识别 App 锁',
  appLockScreenTitle: 'JMlis 已锁定',
  appLockScreenSubtitle: '请使用指纹、面容 ID 或设备锁屏密码解锁继续阅读',
  appLockUnlockBtn: '解锁进入',
  readerLoadFailed: '未能加载章节图片',
  readerNextChapterBarTpl: '继续阅读下一话：{chapter}',
  readerNextChapterRtlTpl: '← 下一话：第 {index} 话',
  readerNextChapterLtrTpl: '下一话：第 {index} 话 →',
  readerBookmarkToggleRemoved: '已移除本页书签（长按可写备注）',
  readerBookmarkToggleSavedTpl: '已收藏第 {page} 页书签（长按可写备注）',
  readerPrevChapterBtn: '‹ 上一话',
  readerTocBtnTpl: '目录 ({count})',
  readerNextChapterBtn: '下一话 ›',
  readerModeVertical: '条漫',
  readerModeLtr: '左→右',
  readerModeRtl: '日漫',
  readerModeDouble: '双页',
  readerImageRetry: '加载失败，点击重试',
  settingsTitle: '我的与设置',
  checkinAlreadyTitle: '今日已签到',
  checkinSuccessTitle: '签到成功',
  checkinFailedTitle: '签到失败',
  pinRequiredTitle: '需要 PIN 锁验证',
  enterPinUnlock: '输入 PIN 解锁',
  pairingSuccessTitle: '配对成功',
  connSuccessTitle: '连接成功',
  configImportedTitle: '已导入配置',
  probeResultTitle: '探测结果',
  currentEffectiveAddrTpl: '{msg}\n当前生效地址：{url}',
  enterLanPinTitle: '输入局域网 PIN 码',
  lanPinPromptTpl: '服务端（{url}）已开启 PIN 锁，请输入 PIN 解锁并获取访问 Token。',
  enterPinPlaceholder: '请输入 PIN 码',
  unlockAndConnect: '解锁并连接',
  unlockFailedTitle: '解锁失败',
  pairingConnFailedTitle: '配对连接失败',
  pairingConnFailedMsgTpl: '无法连接到配对地址（{urls}），已保留当前地址：\n{prev}\n\n请确认双方设备处于同一局域网，且服务端防火墙已放行对应端口。',
  replaceWithImported: '仍替换为导入地址',
  keepOriginalAddr: '保留原地址',
  importPairingTitle: '导入局域网配对串',
  importPairingPlaceholder: '粘贴 jmlis://connect?... 或 http://IP:8800',
  importAndConnect: '导入并连接',
  invalidFormatTitle: '格式无效',
  invalidPairingMsg: '请粘贴配对页复制的 jmlis://connect?... 配对串或完整 http 地址。',
  alreadyLatestTitle: '已是最新版本',
  alreadyLatestMsgTpl: '当前版本 v{cur} 已是最新（远端最新：{tag}）。',
  checkUpdateFailedTitle: '检查更新失败',
  cannotOpenBrowserTitle: '无法打开浏览器',
  manualVisitRepoTpl: '请手动访问项目仓库：\n{url}',
  statusProbing: '探测中...',
  statusLanCompactMsTpl: '局域网 {ms}ms',
  statusLanCompact: '已连局域网',
  statusLanFullMsTpl: '已连接局域网 · {ms}ms',
  statusLanFull: '已连接局域网',
  statusNeedPin: '需 PIN 解锁',
  statusLanUnreachable: '局域网未连通',
  statusDirectCompact: '直连',
  statusDirectFull: '直连模式',
  coinLabelTpl: '金币 {coin} · {channel}',
  channelLanSync: '局域网同步',
  channelDirectSession: '直连会话',
  checkingIn: '签到中...',
  dailyCheckin: '每日签到',
  dailyCalendar: '签到日历',
  logout: '退出登录',
  notLoggedInTitle: '未登录 JM 账号',
  notLoggedInDesc: '支持直连与局域网模式登录',
  sectionHybridMode: '混合模式策略',
  prefAuto: '自动切换',
  prefLanOnly: '仅局域网',
  prefDirectOnly: '仅直连',
  lanConnectedDesc: '已连接局域网服务端（支持进度同步、发表评论与服务器缓存）',
  lanPinDesc: '局域网服务端已开启 PIN 锁，请配对或验证 PIN Token',
  lanUnreachableDesc: '当前强制局域网模式，但未探测到服务端连通',
  directPinDesc: '检测到局域网服务端已开启 PIN 锁，完成解锁后即可切入局域网模式',
  directDesc: '当前为直连禁漫模式（支持登录、收藏与签到）',
  sectionLanAddress: '局域网服务端地址',
  connectedLatencyTpl: '● 已连通 ({ms}ms)',
  connectedNoLatency: '● 已连通',
  addressLabel: '地址',
  tokenLabel: 'Token',
  tokenPlaceholder: '可选（开启 PIN 时填写）',
  probingConnection: '正在探测连接...',
  saveAndProbe: '保存并探测连接',
  scanPairingQr: '扫码配对局域网服务端',
  scanPairingQrSub: '扫描电脑端或服务端设置页中的配对二维码一键连接',
  pastePairingUri: '粘贴配对串快速导入',
  pastePairingUriSub: '从电脑端或服务端设置页复制 jmlis:// 配对串一键填入',
  desktopLanPairingTitle: '手机扫码配对（局域网共享）',
  desktopLanPairingConnectedHint: '手机端打开 JMlis「我的与设置 → 局域网 → 扫码配对」，扫描下方二维码即可同步进度并访问本机书库。',
  desktopLanPairingOfflineHint: '当前未连接局域网服务端。如需手机扫码同步进度与共享书库，请先运行项目根目录的 start-panel.bat 启动本地服务端（或填写 NAS 服务端地址），连通后将在此自动显示配对二维码。',
  desktopProbeLocalhostBtn: '探测本机 127.0.0.1:8800',
  desktopCopyPairingUri: '复制配对串',
  desktopPairingCopied: '已复制配对串',
  desktopRefreshQr: '刷新二维码',
  desktopLanAddressesLabel: '局域网地址',
  statusHostSharingCompact: '局域网共享中',
  statusDesktopSyncCompact: '已连电脑',
  statusDesktopSyncCompactMsTpl: '电脑 · {ms}ms',
  statusDesktopSyncFull: '已连接电脑同步',
  statusDesktopSyncFullMsTpl: '已连电脑 · {ms}ms',
  desktopSyncConnectedDesc: '已连接电脑客户端（自动双向同步历史/书签/书单/追漫并共享电脑离线书库；在线浏览保持直连）',
  desktopLanHostSectionTitle: '本机局域网共享（手机扫码直连电脑）',
  desktopLanHostToggleTitle: '开启本机局域网服务',
  desktopLanHostRunningSubTpl: '正在监听端口 {port} · 无需启动 Python / start-panel.bat',
  desktopLanHostStoppedSub: '开启后生成配对二维码，手机扫码即可同步进度并共享本机离线书库',
  desktopLanHostRunningHint: '手机打开 JMlis「我的与设置 → 局域网 → 扫码配对」，扫描下方二维码即可连接本机（双向同步历史/书签/书单/追漫/标签，并访问电脑已下载离线漫画）。',
  desktopLanHostStoppedHint: '开启上方开关后，电脑客户端会直接内置轻量局域网服务并立即显示二维码，无需安装 Python 或额外运行 start-panel.bat。',
  desktopLanHostFirewallTip: '若手机扫码无法连通，请确认处于同一 Wi-Fi 并在 Windows 防火墙中允许 JMlis 专用网络入站访问。',
  desktopLanHostPortLabel: '监听端口',
  desktopLanHostPinLabel: '访问 PIN',
  desktopLanHostPinPlaceholder: '留空则局域网内免密配对（可选）',
  desktopLanHostApplyBtn: '应用端口 / PIN',
  desktopLanHostSharedCountTpl: '已共享 {count} 本本机离线漫画',
  desktopLanHostLastSyncTpl: '最近同步：{time}（{ip}）',
  desktopExternalLanSectionTitle: '连接外部局域网服务端（NAS / 独立服务端）',
  desktopLanHostPortInvalidMsg: '请输入 1024–65535 之间的有效端口号',
  desktopStorageSectionTitle: '下载与存储',
  offlineDirTitle: '漫画离线下载目录',
  offlineDirBadgeDefault: '默认',
  offlineDirBadgeCustom: '自定义',
  offlineDirDefaultFallback: '系统“文档”目录 / offline',
  offlineDirStatsTpl: '已缓存 {albums} 本漫画 · 约 {size}',
  offlineDirEmptySub: '当前目录暂无离线漫画 · 可选择 D/E 盘等任意目录',
  offlineDirChangeBtn: '更改目录',
  offlineDirOpenBtn: '打开目录',
  offlineDirResetBtn: '恢复默认',
  offlineDirPickerTitle: '选择漫画离线下载目录',
  offlineDirConfirmTitle: '更改漫画下载目录',
  offlineDirResetConfirmTitle: '恢复默认下载目录',
  offlineDirConfirmMsgTpl: '当前目录已存在离线漫画：\n{old}\n\n目标目录：\n{next}\n\n是否将现有漫画一并迁移到新目录？',
  offlineDirMigrateAndSwitch: '迁移现有漫画并切换',
  offlineDirSwitchOnly: '仅切换目录（不迁移）',
  offlineDirMigratingTitle: '正在迁移离线漫画...',
  offlineDirMigratingSub: '跨盘复制可能需要几秒至数分钟，请勿关闭程序',
  offlineDirMigratedDoneTpl: '已迁移 {files} 个文件并切换至：{path}',
  offlineDirMigratedCleanupWarnTpl: '已迁移 {files} 个文件至新目录，但有 {count} 个旧文件因被占用未能删除，可稍后手动清理',
  offlineDirSwitchedDoneTpl: '下载目录已切换至：{path}',
  offlineDirSameNotice: '所选目录与当前目录相同',
  offlineDirActiveDownloadsErr: '当前有正在进行的下载任务，请先暂停或等待完成后再更改目录',
  offlineDirNestedPathErr: '目标目录不能与当前目录互为父子目录，请选择其他位置',
  offlineDirInvalidTargetErr: '所选目录不可写或无法访问，请更换其他路径',
  offlineDirOpenFailed: '无法打开该目录',
  customHiddenCoverTitle: '隐藏封面样式',
  customHiddenCoverDefaultSub: '当前使用：默认简约封面（未设置自定义图片）',
  customHiddenCoverCustomSub: '当前使用：自定义隐藏封面',
  customHiddenCoverPickBtn: '选择图片',
  customHiddenCoverResetBtn: '恢复默认',
  customHiddenCoverPickerTitle: '选择自定义隐藏封面图片',
  customHiddenCoverSaved: '已更新自定义隐藏封面',
  customHiddenCoverCleared: '已恢复默认隐藏封面',
  customHiddenCoverInvalidErr: '所选图片无效或超过 20 MB，请重新选择',
  sectionAppProxy: '应用网络代理（直连模式）',
  enableAppProxy: '启用应用代理',
  proxyOnSubTpl: '已开启：{scheme}://{host}:{port}（内网自动直连）',
  proxyReadyOffSub: '已关闭（当前直连，已填代理配置已保留）',
  proxyIncompleteSub: '请先填写完整代理地址与端口后再开启',
  incompleteConfigTitle: '未填写完整配置',
  incompleteProxyMsg: '请先填写完整有效的代理地址与端口（如 http://127.0.0.1:7890 或 socks5://127.0.0.1:7891）后再开启代理开关。',
  proxyAddressLabel: '代理地址',
  usernameLabel: '用户名',
  optionalNoAuth: '可选（无认证留空）',
  passwordLabel: '密码',
  optionalAutoEscape: '可选（自动处理特殊字符）',
  testingProxy: '正在测试代理连通性...',
  testProxyConn: '测试代理连通',
  cannotTestTitle: '无法测试',
  cannotTestProxyMsg: '请先填写完整有效的代理地址与端口（如 http://127.0.0.1:7890 或 socks5://127.0.0.1:7891）后再测试。',
  testPassTitle: '测试通过',
  testFailTitle: '连通失败',
  saveProxyConfig: '保存代理配置',
  invalidProxyTitle: '代理地址格式无效',
  invalidProxyMsg: '请使用 http://IP:端口 或 socks5://IP:端口（需包含 1-65535 有效端口），或 http://用户名:密码@代理IP:端口。',
  proxySavedTitle: '代理配置已保存',
  proxySavedOnMsgTpl: '已启用代理：{scheme}://{host}:{port}',
  proxySavedOffMsg: '配置已保存；当前代理开关为关闭状态（仍走直连）。',
  proxyFooterNote: '支持 HTTP（含 Basic/Digest 账密认证）与 SOCKS5 代理，也支持直接粘贴 http://用户名:密码@代理IP:端口；关闭开关将恢复直连并保留配置。LAN 服务端与内网地址自动直连。',
  sectionDirectDomains: '直连节点测速与置顶',
  directApiDomainsLabel: '直连 API 节点',
  directImageDomainsLabel: '直连图床 CDN',
  probeDirectDomainsBtn: '一键测速直连节点',
  probingDirectDomainsBtn: '正在测速节点...',
  resetDirectDomainsBtn: '恢复默认自动调度',
  pinFastestNodes: '按最快置顶',
  pinNode: '置顶',
  primaryNodeBadge: '当前优先',
  nodeUnreachable: '不可达',
  directDomainsNote: '仅作用于直连模式，置顶顺序会保存在本地；若当前优先节点不可用仍会自动回退备选节点。',
  refreshOfficialDomainsBtn: '刷新官方分流并测速',
  addCustomDomainBtn: '添加自定义域名',
  customDomainInputTitle: '添加自定义节点域名',
  customDomainInputHint: '例如 www.cdnhth.net',
  customDomainTag: '自定义',
  customDomainAdded: '自定义域名已添加并参与调度',
  customDomainRemoved: '已删除自定义域名',
  customDomainInvalid: '请输入有效的域名（如 www.cdnhth.net）',
  mediaCacheSectionTitle: '媒体缓存与首屏快照',
  mediaCacheStatsTpl: '封面 {covers} 张 · 章节页 {pages} 张 · 共 {mb} MB',
  mediaCacheEmpty: '暂无缓存文件',
  clearMediaCacheBtn: '清理缓存与快照',
  clearMediaCacheDone: '已清理媒体缓存与首屏快照（不影响离线下载）',
  sectionBlockedTags: '黑名单',
  blockedTagsPlaceholder: '输入关键词，如 重口、#NTR...',
  blockedPlaceholderTag: '输入标签名，如 重口、NTR...',
  blockedPlaceholderAuthor: '输入要屏蔽的作者名...',
  blockedPlaceholderTitle: '输入要屏蔽的标题关键词...',
  blockedTagsEmpty: '当前未设置屏蔽词（连入局域网后将自动跨端同步）',
  blockedScopeAll: '全部',
  blockedScopeTag: '仅标签',
  blockedScopeAuthor: '仅作者',
  blockedScopeTitle: '仅标题',
  blockedScopeTagShort: '标签',
  blockedScopeAuthorShort: '作者',
  blockedScopeTitleShort: '标题',
  blockedExact: '精确',
  blockedMatchExactLabel: '精确匹配',
  blockedMatchContainsLabel: '包含匹配',
  blockedComposerHint: '本次添加',
  blockedRuleCountTpl: '{count} 条规则',
  blockedEditRuleTitleTpl: '编辑规则「{term}」',
  blockedEditRuleDesc: '每条黑名单可独立设置匹配范围与精确度',
  blockedDeleteRule: '移除此规则',
  blockedClearConfirmTitle: '清空黑名单',
  blockedClearConfirmMsgTpl: '确定清空全部 {count} 条黑名单规则吗？',
  blockedEmptyTitle: '暂无黑名单规则',
  blockedEmptySub: '可按标签、作者、标题或全局单独添加，连入局域网自动同步',
  blockedClearAll: '清空全部',
  blockedEnrichLabel: '自动补全列表标签',
  blockedEnrichDesc: '存在屏蔽词时后台低频补全缺失的列表标签（带持久化缓存与限流熔断，无屏蔽词不请求）',
  blockedSyntaxHint: '支持自动去 # 号、简繁互通与 tag:/author:/title:/=精确 前缀；短英文词（如 AI、BL、NTR）按词边界匹配防误杀；不会隐藏收藏与书架。',
  tagsBlockOption: '加入内容屏蔽',
  tagsBlockOptionDesc: '在首页、探索与搜索列表中自动隐藏含此标签的作品',
  tagsBlockAddedTpl: '已加入屏蔽：{rule}',
  tagsBlockRemovedTpl: '已移出屏蔽：{rule}',
  albumBlockedBannerTitleTpl: '该作品命中屏蔽规则「{rule}」',
  albumBlockedBannerDesc: '已为你折叠阅读与下载入口。若确认需要查看，可点击下方按钮临时展开。',
  albumBlockedReveal: '仍要查看',
  albumQuickBlock: '屏蔽标签/作者',
  albumQuickBlockTitle: '快速屏蔽本作品标签或作者',
  albumQuickBlockAuthors: '作者',
  albumQuickBlockTags: '标签',
  sectionLocalFavoriteTags: '本地收藏标签',
  localFavoriteTagsPlaceholder: '输入常用标签，如 全彩、单行本...',
  localFavoriteTagsEmpty: '当前未设置本地收藏标签（未登录也可用，并支持局域网跨端同步）',
  localFavCountTpl: '{count} 个标签',
  localFavEmptyTitle: '暂无本地收藏标签',
  localFavEmptySub: '未登录也可保存常用检索标签，连入局域网自动同步',
  tagsPanelTitle: '我的收藏标签',
  tagsCloudSection: '云端收藏标签',
  tagsLocalSection: '本地收藏标签',
  tagsCloudBadgeTpl: '云端 {count}',
  tagsLocalBadgeTpl: '本地 {count}',
  tagsManage: '管理',
  tagsRefresh: '刷新云端',
  tagsLoginHint: '登录禁漫账号后可同步原版云端收藏标签',
  tagsGoLogin: '去登录',
  tagsCloudEmpty: '云端暂无收藏标签',
  tagsLocalEmpty: '暂无本地收藏标签，点右上角管理即可添加',
  tagsAddPlaceholder: '添加本地收藏标签...',
  tagsCopyToLocal: '存一份到本地',
  tagsCopyToCloud: '同步到云端',
  tagsCollectTag: '收藏标签',
  tagsCollectedTag: '已收藏标签',
  tagsSheetTitleTpl: '收藏标签 #{tag}',
  tagsCloudOption: '云端收藏（禁漫账号）',
  tagsCloudOptionDesc: '同步到禁漫原版账号，含标签更新时间统计',
  tagsLocalOption: '本地收藏（跨端同步）',
  tagsLocalOptionDesc: '未登录/离线可用，连入局域网自动跨端同步',
  tagsSearchThisTag: '按该标签搜索漫画',
  tagsToastCloudAdded: '已添加到云端收藏标签',
  tagsToastCloudRemoved: '已从云端收藏标签移除',
  tagsToastLocalAdded: '已添加到本地收藏标签',
  tagsToastLocalRemoved: '已从本地收藏标签移除',
  sectionAppearanceAndAbout: '语言、外观与关于',
  settingsTabAccount: '我的',
  settingsTabBlacklist: '黑名单与标签',
  settingsTabAppearance: '外观与阅读',
  settingsTabLan: '局域网',
  settingsTabProxy: '代理',
  sectionUpdatesAndAbout: '更新与关于',
  sectionInterfaceSettings: '界面与隐私',
  sectionReaderDefaults: '阅读器默认',
  languageTitle: '界面语言',
  langZhHans: '简中',
  langZhHant: '繁中',
  langEn: 'English',
  remoteConvTitle: '漫画内容繁转简',
  remoteConvSub: '将 JM 服务器返回的繁体标题、简介、标签与评论转为简体中文',
  remoteConvAuto: '跟随语言',
  remoteConvAlways: '始终转简',
  remoteConvOff: '保持原文',
  themeTitle: '外观主题',
  themeSystem: '跟随系统',
  themeLight: '浅色',
  themeDark: '深色',
  coverPrivacyTitle: '封面隐私模式',
  coverPrivacySub: '模糊模式支持点击封面临时预览',
  coverShow: '显示',
  coverBlur: '模糊',
  coverHide: '隐藏',
  gridColumnsTitle: '作品网格列数',
  gridColumnsSub: '作用于列表与书架页；3 列及以上时隐藏排行与 ID 角标，保留分类标签',
  gridColumnsAuto: '自动',
  gridColumns2: '2 列',
  gridColumns3: '3 列',
  gridColumns4: '4 列',
  defaultReaderModeTitle: '默认阅读模式',
  readerPreloadTitle: '阅读器预加载页数',
  readerPreloadSettingsSub: '提前下载并解密后续页面，减少翻页等待',
  autoCheckUpdatesTitle: '启动时自动检查更新',
  autoCheckUpdatesSub: '自动检索 GitHub Releases 最新版本并提示更新',
  checkAppUpdateTitle: '检查应用更新',
  checkingUpdatesSub: '正在检索 GitHub Releases...',
  newVersionFoundSubTpl: '发现新版本 {tag}，点击下载并安装',
  checkUpdateIdleSub: '从 GitHub Releases 检查并下载最新版本',
  newVersionBadge: '新版本',
  aboutSubtitleTpl: 'v{ver} · 好用请给作者点个 Star ~',
  starBtn: '去点 Star',
  dailyCalendarFallback: '每日签到日历',
  dailyStreakTpl: '本月已打卡 {days} 天',
  dailyProgressTpl: '进度 {progress}',
  daily3DaysTpl: '满3天 +{coin}金币/+{exp}经验',
  daily7DaysTpl: '满7天 +{coin}金币/+{exp}经验',
  dailyBonusChar: '奖',
  dailyCheckedToday: '今日已完成打卡',
  dailyCheckinNow: '立即打卡签到',
  qrTitle: '扫码配对',
  qrHint: '将镜头对准电脑端或服务端「设置 → 局域网配对」中的二维码',
  qrInvalid: '未识别到 JMlis 配对二维码，请对准设置页中的配对二维码',
  qrImageNotFound: '所选图片中未识别到有效的 JMlis 配对二维码',
  qrImageParseFailed: '解析图片二维码失败，请直接对准二维码或使用手动粘贴',
  qrNoPermissionTitle: '未获得相机权限',
  qrUnsupportedTitle: '当前设备不支持相机扫码',
  qrFailedTitle: '相机启动失败',
  qrNoPermissionMsg: '请在系统设置中允许 JMlis 访问相机，或点击下方从相册识别配对二维码。',
  qrUnsupportedMsg: '可以使用下方「从相册识别二维码」，或返回设置页手动粘贴配对串。',
  qrAnalyzing: '正在识别图片...',
  qrPickFromAlbum: '从相册识别二维码',
  updateCachedReady: '已缓存新版安装包，可直接安装',
  updatePartialKeptTpl: '已保留 {bytes} 进度，可继续下载',
  updateResuming: '正在从断点继续下载...',
  updateDownloadingFromGh: '正在从 GitHub Releases 下载安装包...',
  updateContinueDownload: '正在继续下载安装包...',
  updateRetryWaitTpl: '网络波动，{sec} 秒后自动第 {attempt}/{max} 次续传...',
  updateDownloadedOpening: '下载完成，正在拉起系统安装器...',
  updateFailedKeptTpl: '已保留 {bytes} 进度，点击下方按钮可继续下载',
  updateCopiedLink: '无法调起浏览器，已将下载链接复制到剪贴板',
  updateFoundTitleTpl: '发现新版本 {tag}',
  updateVersionMetaTpl: '当前 v{cur} → 最新 {tag}',
  updatePublishedAtTpl: '发布于 {date}',
  updateEmptyBody: '本次发布暂无详细更新说明，建议更新至最新版本以获得更佳体验。',
  updateProgressPctTpl: '正在下载安装包 {pct}%',
  updateProgress: '正在下载安装包...',
  updateKeptPctTpl: '已保留下载进度 {pct}%',
  updateKeptProgress: '已保留部分下载进度',
  updateCancelDownload: '取消下载',
  updateOpeningInstaller: '正在打开安装器...',
  updateInstallNow: '立即安装更新',
  updateResumePctTpl: '继续下载 ({pct}%)',
  updateResume: '继续下载',
  updateDownloadAndInstall: '下载并安装',
  updateGoGithub: '前往 GitHub 下载',
  updateOpenInBrowser: '浏览器打开',
  updateIgnoreVersion: '忽略此版本',
  desktopSectionTitle: '桌面窗口与快捷键',
  desktopHotkeyTitle: '全局唤醒 / 老板键',
  desktopHotkeySub: '后台一键唤起并聚焦，前台再按立即隐入托盘',
  desktopHotkeyDialogTitle: '设置全局唤醒热键',
  desktopHotkeyDialogHint: '请按下包含 Ctrl / Alt / Shift 的组合键',
  desktopHotkeyNeedMod: '请至少包含 Ctrl、Alt、Shift 或 Win 中的一个修饰键',
  desktopHotkeyResetDefault: '恢复默认',
  desktopHotkeySaveFailed: '该热键可能已被其他程序占用，请尝试其他组合',
  desktopMinimizeToTrayTitle: '关闭窗口时最小化到托盘',
  desktopMinimizeToTraySub: '关闭后仍在后台常驻，随时通过热键或托盘图标唤醒',
  desktopAlwaysOnTopTitle: '窗口始终置顶',
  desktopAlwaysOnTopSub: '将 JMlis 保持在其他应用窗口上方',
  desktopResetWindowTitle: '重置窗口大小与位置',
  desktopResetWindowSub: '恢复默认 1180×780 居中窗口',
  desktopResetWindowDone: '已重置窗口尺寸与位置',
  desktopOpenFolder: '打开所在文件夹',
  desktopDownloadUpdate: '下载更新包',
  desktopQuickSearchTip: '全局检索 (Ctrl+K)',
  desktopPrivacyTip: '切换隐藏封面',
  desktopPinTip: '窗口置顶',
  desktopMinimizeTip: '最小化',
  desktopMaximizeTip: '最大化',
  desktopRestoreTip: '还原',
  desktopCloseTip: '关闭',
  desktopTrayShowHide: '显示 / 隐藏 JMlis',
  desktopTrayQuit: '退出 JMlis',
  gridColumns5: '5 列',
  gridColumns6: '6 列',
);

const AppStrings _zhHant = AppStrings(
  tabHome: '探索',
  tabExplore: '排行',
  tabLibrary: '書架',
  tabSettings: '我的',
  ok: '好',
  cancel: '取消',
  close: '關閉',
  done: '完成',
  save: '儲存',
  create: '建立',
  delete: '刪除',
  retry: '重試',
  reload: '重新載入',
  clearAll: '清空全部',
  add: '新增',
  back: '返回',
  selectPlaceholder: '請選擇',
  prevPage: '上一頁',
  nextPage: '下一頁',
  jump: '跳轉',
  pageNumberTpl: '第 {page} 頁',
  loadFailedTpl: '載入失敗：{msg}',
  featuredComic: '精選漫畫',
  anonymousReader: '匿名讀者',
  anonymous: '匿名',
  spoiler: '劇透',
  emptyComment: '（空評論）',
  viewAlbumTpl: '查看 JM{id} →',
  reply: '回覆',
  previewCover: '臨時預覽封面',
  blurCover: '恢復模糊封面',
  resume: '續讀',
  login: '登入',
  loginSheetTitle: '登入 JM 帳號',
  loginChannelLan: '區域網路服務端登入',
  loginChannelDirect: '直連 APP 通道登入',
  loginChannelTpl: '目前通道：{channel}（支援雲端收藏與簽到）',
  usernameOrEmail: '使用者名稱或信箱',
  password: '密碼',
  rememberCredentials: '記住帳號密碼',
  rememberCredentialsHint: '加密儲存在系統安全儲存空間中，登出後免重複填寫',
  enterCredentials: '請輸入使用者名稱與密碼',
  modeLan: '區域網路',
  modeDirect: '直連',
  modeDesktopSync: '已連電腦',
  homeTitle: '探索精選畫廊',
  homeFeaturedTpl: '當期精選：{title}',
  homeSubtitle: '清透玻璃操作層 · 暖紙實體閱讀面',
  homeSearchHint: '搜尋漫畫名、JM 車號、作者或標籤...',
  continueReading: '繼續閱讀',
  pageShortTpl: '第 {page} 頁',
  viewMore: '查看更多',
  sectionSwipeHintTpl: '{count} 部 · 橫向捲動',
  latestUpdates: '最新更新',
  fallbackCategoryTitle: '分類作品',
  totalWorksTpl: '共 {count} 部',
  noMoreOnPage: '本頁暫無更多作品',
  emptyCategory: '該分類下暫無作品',
  exploreTitle: '排行與分類',
  exploreTabRanking: '排行榜',
  exploreTabFilter: '分類篩選',
  exploreTabWeek: '每週必看',
  exploreTabForum: '討論區',
  rankDay: '日榜',
  rankWeek: '週榜',
  rankMonth: '月榜',
  rankAll: '總榜',
  rankLikes: '最多愛心',
  rankLatest: '最新',
  searchTypeAll: '全部',
  searchTypeAuthor: '作者',
  searchTypeTag: '標籤',
  searchTypeWork: '作品',
  searchTypeActor: '角色',
  timeAll: '全部',
  timeToday: '今天',
  timeWeek: '本週',
  timeMonth: '本月',
  orderMostViewed: '最多觀看',
  orderMostLiked: '最多點讚',
  orderLatest: '最新',
  orderPages: '頁數',
  orderRating: '評分',
  orderComments: '評論',
  orderViewShort: '觀看',
  orderLikeShort: '點讚',
  exploreSearchHint: '搜尋漫畫名、JM 車號、作者、標籤...',
  directAlbumJumpTpl: '直達車號詳情：JM{id}',
  missingAlbumBannerTpl: '未找到車號 JM{id} 對應的漫畫，已為你展示關鍵字搜尋結果。',
  allSubCategories: '全部子分類',
  tagBlocksTitle: '分類標籤區塊',
  tagBlocksDefaultTitle: '精選標籤',
  officialHotTagsTitle: '官方熱搜',
  directFilterTip: '直連模式使用 APP 介面；切換區域網路模式可解鎖二級子分類與評分/評論排序',
  selectWeekIssue: '選擇期數',
  weekIssueTpl: '第{id}期',
  exploreEmptyResults: '暫無符合條件的作品',
  exploreBlockedAllTpl: '目前頁面 {count} 部作品均已被屏蔽詞隱藏',
  searchShortQueryEmpty: 'JM 原站常規搜尋需輸入至少 2 個字元，單字元僅作者搜尋可能命中結果',
  rankingCosplayTimeEmpty: 'JM 上游 Cosplay 分類暫無日/週/月榜資料，請切換「最新」「最多愛心」或「總榜」查看',
  chooseCloudFolder: '選擇雲端收藏夾',
  defaultCloudFolder: '預設收藏夾 (全部)',
  manageCloudFav: '管理雲端收藏',
  moveToOtherCloudFolder: '新增到其他雲端資料夾',
  removeFav: '取消收藏',
  chooseTargetCloudFolder: '選擇目標雲端資料夾',
  favOpFailed: '收藏操作失敗',
  chooseOfflineFolderTitle: '儲存到哪個本機資料夾',
  chooseOfflineFolderHint: '可在「書架 → 本機書單 → 已下載漫畫」隨時調整',
  uncategorizedDefault: '未分類（預設）',
  uncategorized: '未分類',
  queuedTitle: '已加入下載佇列',
  alreadyQueuedTitle: '已在下載佇列中',
  queuedBodyTpl: '已將 {count} 話加入本機離線下載佇列，離開此頁面仍會在背景持續下載。可在「書架 → 本機書單 → 已下載漫畫」查看即時進度。',
  alreadyQueuedBody: '所選章節正在佇列或下載中，無需重複新增。',
  serverDlCreated: '已建立下載任務',
  serverDlCreatedBodyTpl: '服務端下載任務 #{id} 已加入佇列',
  serverDlStartedBody: '服務端已開始下載',
  serverDlCreateFailed: '建立下載失敗',
  newShelfTitle: '新增本機書單',
  enterShelfName: '輸入書單名稱',
  createAndJoin: '建立並加入',
  renameFolder: '重新命名資料夾',
  deleteFolder: '刪除資料夾',
  renameShelfTitle: '重新命名本機書單',
  enterNewName: '輸入新名稱',
  addToLocalShelf: '加入本機書單',
  newPlus: '+ 新增',
  noShelvesHint: '暫無本機書單，點擊右上角「+ 新增」',
  worksCountTpl: '{count} 部作品',
  readShelvesFailed: '讀取書單失敗',
  selectCacheChapterTitle: '選擇要離線快取的章節',
  chapterLabelTpl: '第 {index} 話 {name}',
  dlComicTitle: '下載漫畫',
  dlStatusActiveTpl: '目前有 {count} 個章節正在背景下載（可在「書架 → 本機書單 → 已下載漫畫」查看明細）',
  dlStatusPausedTpl: '目前有 {count} 個章節已暫停或待重試',
  dlStatusWithServer: '可下載到本機離線閱讀，或建立區域網路服務端下載任務',
  dlStatusDirect: '將解密後的漫畫章節下載到本機，支援背景佇列與斷網閱讀',
  pausePhoneDl: '暫停目前本機下載',
  resumePhoneDlTpl: '繼續 / 重試本機下載 ({count} 話)',
  cancelIncompleteDl: '取消本作未完成的下載任務',
  downloadToPhone: '下載到本機（離線閱讀）',
  downloadFirstChTpl: '下載第 {index} 話到本機',
  selectChaptersToPhone: '選擇章節下載到本機',
  downloadAllToPhoneTpl: '下載全部到本機 ({count} 話)',
  dlServerFolder: '下載到區域網路服務端 · 圖片資料夾',
  dlServerZip: '下載到區域網路服務端 · ZIP 壓縮包',
  dlServerCbz: '下載到區域網路服務端 · CBZ 歸檔',
  dlServerCbzByChapter: '下載到區域網路服務端 · 按章節獨立 CBZ',
  dlServerPdf: '下載到區域網路服務端 · PDF 文件',
  dlServerLongImg: '下載到區域網路服務端 · 長圖 PNG',
  directCommentUnsupported: '暫不支援直連發表評論',
  directCommentUnsupportedMsg: '目前處於直連模式，僅支援瀏覽評論。如需發表評論或回覆請切換至區域網路服務端模式。',
  gotIt: '知道了',
  replyToTpl: '回覆 @{user}',
  postCommentTitle: '發表評論',
  commentPlaceholder: '寫下你的評論（需服務端已登入 JM 帳號）',
  containsSpoiler: '包含劇透',
  send: '發送',
  trackOpFailed: '追漫操作失敗',
  copiedAlbumIdTpl: '已複製車號：{id}',
  copiedIdTpl: '已複製編號：{id}',
  tracking: '追漫中',
  track: '追漫',
  viewsCountTpl: '{count} 閱讀',
  likesCountTpl: '{count} 喜歡',
  pagesUnitTpl: '{count} 頁',
  pubDateTpl: '發佈 {date}',
  authorBadgeTpl: '作者: {name}',
  workBadgeTpl: '原作: {name}',
  actorBadgeTpl: '角色: {name}',
  introTitle: '作品簡介',
  noIntro: '暫無簡介',
  singleChapterMetaTpl: '單章節 ({pages}P)',
  multiChapterMetaTpl: '共 {count} 話 · {pages}P',
  pubTimeTpl: '發佈時間：{date}',
  updateTimeTpl: '更新時間：{date}',
  relatedComics: '相關推薦',
  singleChapterCountTpl: '共 1 話 ({pages}P)',
  totalChaptersTpl: '共 {count} 話',
  viewAll: '查看全部',
  reverseOrder: '倒序',
  forwardOrder: '正序',
  noChapters: '暫無章節',
  pagesProgressTpl: '{done}/{total}頁',
  downloading: '下載中',
  queued: '排隊中',
  paused: '已暫停',
  failed: '失敗',
  offlineCached: '已離線',
  singleChapterPageMetaTpl: '單章節 · 共 {pages}P',
  lastRead: '上次閱讀',
  collapseChapters: '收起部分章節',
  viewAllChaptersTpl: '查看全部 ({count} 話)',
  allCommentsTpl: '全部評論 ({count})',
  writeComment: '寫評論',
  noComments: '暫無評論',
  downloadBtn: '下載',
  chaptersDoneBatchTpl: '{done}/{total}話',
  tabIntro: '介紹',
  tabChaptersTpl: '目錄 ({count})',
  tabCommentsTpl: '評論 ({count})',
  continueReadingPageTpl: '繼續閱讀 (第{page}頁)',
  startReadingPagesTpl: '開始閱讀 ({pages}P)',
  startReading: '開始閱讀',
  favorited: '已雲藏',
  favorite: '雲收藏',
  defaultLocalFavShelfName: '本機收藏',
  localFavBtn: '本機',
  localFavSavedCountTpl: '本機·{count}',
  localFavAddedHint: '已加入「本機收藏」（長按可選其他書單）',
  localFavAddedDetailHint: '已加入「本機收藏」（再次點擊或長按管理書單）',
  localFavRemovedHint: '已移出「本機收藏」',
  localFavRemovedStillInOthersTpl: '已從預設「本機收藏」移出（仍在其他 {count} 個書單中）',
  libraryTitle: '書架',
  libTabFav: '雲端收藏',
  libTabShelves: '本機書單',
  libTabTrackedCountTpl: '追漫 ({count})',
  libTabTracked: '追漫',
  libTabBookmarks: '書籤',
  libTabHistory: '閱讀歷史',
  libTabLanLib: '區域網路書庫',
  libTabDownloads: '下載佇列',
  newOfflineFolderTitle: '新增離線資料夾',
  enterFolderName: '輸入資料夾名稱',
  deleteOfflineFolderTitle: '刪除離線資料夾',
  deleteOfflineFolderMsgTpl: '確定刪除「{name}」嗎？（資料夾內已下載的漫畫會保留並移回「未分類」）',
  moveToFolderTitle: '移動到資料夾',
  deleteLocalShelfTitle: '刪除本機書單',
  deleteLocalShelfMsgTpl: '確定刪除「{name}」嗎？（不會刪除已下載的本機漫畫檔案）',
  chooseOfflineFolderShort: '儲存到哪個離線資料夾',
  highSpeedCacheStarted: '已開始高速快取到本機',
  alreadyInOfflineQueue: '已在離線佇列中',
  highSpeedCacheMsgTpl: '已將「{title}」的 {count} 個章節加入離線快取佇列（直走區域網路高速傳輸，可在「本機書單 → 已下載漫畫」查看進度）。',
  alreadyInQueueMsg: '該作品章節正在佇列或已加入下載任務。',
  cacheFailed: '快取失敗',
  localPdfAlertMsg: '該本機項目為 PDF 文件，請使用系統 PDF 閱讀器開啟或從服務端匯出。',
  lanActionMetaTpl: '{chapters} 話 · {mb} MB',
  cacheToPhoneHighSpeed: '快取到本機離線（區域網路高速）',
  viewOnlineDetail: '查看線上作品詳情',
  readNowSingleTpl: '立即閱讀 ({label})',
  readChapterIdxTpl: '閱讀第 {index} 話',
  readChapterNameTpl: '閱讀 · {name}',
  favLoginTitle: '登入後同步雲端收藏',
  favLoginDesc: '無論處於區域網路還是直連模式，均可直接登入 JM 帳號瀏覽與管理收藏夾。',
  loginNow: '立即登入',
  sessionExpiredTitle: '登入狀態已過期',
  sessionExpiredMessage: '登入狀態已過期，請重新登入 JM 帳號後重試。',
  reloginNow: '重新登入',
  favOrderTime: '收藏時間',
  favOrderUpdate: '更新時間',
  favLoadFailedTpl: '載入收藏失敗：{msg}',
  favEmpty: '收藏夾暫無漫畫',
  clearAllHistoryTitle: '清空全部閱讀歷史',
  clearAllHistoryMsg: '確認清空全部閱讀歷史紀錄？此操作無法復原。',
  clear: '清空',
  emptyHistory: '暫無閱讀歷史',
  recentHistoryCountTpl: '最近閱讀 {count} 條',
  historyLocalPrefix: '本機 · ',
  historyProgressTpl: '{prefix}讀至第 {page} / {total} 頁',
  chapterShortTpl: '第 {chapter} 章',
  historyChapterProgressTpl: '讀至第 {chapter} / {total} 章',
  novelContinueReadingChapterTpl: '繼續閱讀 (第{chapter}章)',
  novelLastRead: '上次讀到',
  updateCheckDone: '更新檢查完成',
  updateCheckFoundTpl: '已檢查 {checked} 部漫畫，發現 {updates} 部有新章節！',
  updateCheckNoneTpl: '已檢查 {checked} 部漫畫，暫無新章節。',
  checkFailed: '檢查失敗',
  emptyTrackedHint: '暫無追漫追蹤\n在任意漫畫詳情頁右上角點擊「追漫」，即可在此集中檢測新章節',
  trackedCountTpl: '共追蹤 {count} 部連載作品',
  checking: '檢查中...',
  checkAllUpdates: '檢查全部更新',
  syncCloudTracked: '同步雲端追漫',
  cloudTrackedTitleTpl: 'JM 帳號雲端追漫 ({count})',
  cloudTrackedEmpty: '雲端暫無連載追蹤作品',
  cloudTrack: '雲端追更',
  cloudTracking: '雲端追更中',
  cloudSyncedTpl: '已同步 {count} 部雲端追漫到本機',
  favContentComic: '漫畫',
  favContentNovel: '小說',
  shelfTypeAll: '全部',
  novelsTitle: '輕小說',
  novelTabAll: '全部小說',
  novelTabFav: '小說收藏',
  novelSearchHint: '搜尋小說標題、作者或關鍵字...',
  novelEmpty: '暫無符合條件的小說',
  novelEmptyFav: '暫無收藏的小說',
  novelLocalBadge: '小說',
  novelLoginNeeded: '請先登入 JM 帳號後管理雲端小說收藏',
  novelFolderAll: '全部收藏',
  novelFolderNew: '新增資料夾',
  manageFolders: '管理',
  cloudFolderManagerTitle: '雲端收藏夾管理',
  noCustomCloudFolders: '暫無自訂收藏夾，點擊右上角新增',
  novelChaptersCountTpl: '章節目錄 ({count})',
  novelRelated: '相關小說推薦',
  novelComments: '小說評論',
  novelStatusEnded: '已完結',
  novelStatusOngoing: '連載中',
  novelToc: '章節目錄',
  novelPrevChapter: '上一章',
  novelNextChapter: '下一章',
  novelEmptyContent: '本章節暫無正文內容（可能需要登入或購買章節）',
  cloudFavAddedHint: '已加入雲端收藏',
  cloudFavRemovedHint: '已取消雲端收藏',
  cloudFavMovedHint: '已移至目標雲端收藏夾',
  novelSwitchedSimp: '已切換為簡體顯示',
  novelSwitchedTrad: '已切換為繁體顯示',
  novelLangSimpShort: '簡',
  novelLangTradShort: '繁',
  novelCodeTpl: 'JM-N{id}',
  creatorsTitle: '創作者',
  creatorTabAuthors: '創作者列表',
  creatorTabWorks: '作品瀏覽',
  creatorSearchAuthorHint: '搜尋創作者名稱...',
  creatorSearchWorkHint: '搜尋創作者作品...',
  creatorAllLangs: '全部語言',
  creatorAllSources: '全部平台',
  creatorSponsors: '贊助支援平台',
  creatorWorksCountTpl: '作者作品 ({count})',
  creatorEmptyAuthors: '暫無創作者資料',
  creatorEmptyWorks: '暫無創作者作品',
  trackedChapterCountTpl: 'JM{id} · 已記錄 {count} 話',
  editBookmarkNoteTitle: '編輯書籤備註',
  bookmarkNotePlaceholder: '輸入備註說明（留空清除）',
  emptyBookmarksHint: '暫無閱讀書籤，可在閱讀器右上角點擊書籤圖示新增',
  bookmarkPageTpl: '{chapter}第 {page} 頁',
  notePrefixTpl: '備註：{note}',
  filePickerError: '無法開啟檔案選擇器',
  preparingImportTpl: '準備匯入 {count} 個檔案...',
  importingLocalComics: '正在匯入本機漫畫',
  unsupportedArchiveErrTpl: '{name}：僅支援 .zip / .cbz 格式，暫不支援 .rar / .7z / .pdf',
  cannotGetLocalPathErr: '{name}：無法取得本機檔案路徑',
  importSummarySuccessTpl: '成功匯入 {count} 本（共 {chapters} 話 · {pages} 頁）',
  importSummaryFailedTpl: '未匯入 ({count})：',
  importDone: '匯入完成',
  importFailed: '匯入失敗',
  importPartial: '部分匯入成功',
  exportTitleTpl: '匯出「{title}」',
  exportDesc: '採用無壓縮快速打包（ZIP_STORED），保留頁序與中繼資料',
  shareCbz: '分享匯出 .cbz（漫畫歸檔，推薦）',
  shareZip: '分享匯出 .zip（通用壓縮包）',
  saveCbz: '儲存到本機目錄 (.cbz)',
  saveZip: '儲存到本機目錄 (.zip)',
  packingArchive: '正在打包漫畫歸檔',
  saveArchiveDialogTitle: '儲存漫畫歸檔',
  exportSuccess: '匯出成功',
  exportSavedTpl: '已儲存為 {file}',
  exportFailed: '匯出失敗',
  offlineChaptersPagesTpl: '{chapters} 話 · {pages} 頁',
  folderLabelTpl: '資料夾：{name}',
  moveFolder: '移動資料夾',
  exportArchive: '匯出歸檔',
  onlineDetail: '線上詳情',
  continueOfflinePageTpl: '繼續離線閱讀（第 {page} 頁）',
  startOfflineReading: '開始離線閱讀',
  dlTasksCountTpl: '下載任務 ({count})',
  cachedChaptersCountTpl: '已快取章節 ({count})',
  chaptersDownloadingHint: '章節正在下載中，完成後即可點擊離線閱讀',
  chapterPagesTapHintTpl: '{pages} 頁 · 點擊離線閱讀',
  deleteWholeOfflineTitle: '刪除整本離線快取',
  deleteWholeOfflineMsgTpl: '確定刪除「{title}」的所有本機快取圖片嗎？',
  deleteWholeOfflineBtn: '刪除本作全部離線快取',
  downloadedBadgeQueueTpl: '已下載 ({count} · 佇列{active})',
  downloadedBadgeTpl: '已下載漫畫 ({count})',
  shelfItemsTab: '書單條目',
  shelfItemsDesc: '僅儲存作品 ID、標題與封面位址，不佔用本機儲存空間',
  shelfDownloadedDesc: '已下載到本機的漫畫，支援資料夾歸類、即時進度與斷網閱讀',
  noShelvesRightTopHint: '暫無書單條目，點擊右上角「+ 新增」',
  emptyShelfHint: '該書單暫無作品，可在作品詳情頁加入本機書單',
  downloadedChip: '已下載',
  allCountTpl: '全部 ({count})',
  uncategorizedCountTpl: '未分類 ({count})',
  orderRecentCached: '最近快取',
  orderByTitle: '作品名稱',
  importZipCbz: '匯入 .zip/.cbz',
  dlQueueHeaderTpl: '下載佇列 ({count})',
  clearFinished: '清理已完成',
  emptyDownloadedAllHint: '暫無已下載漫畫，可在作品詳情頁點擊「下載」，或點擊「匯入 .zip/.cbz」新增本機歸檔',
  emptyDownloadedFolderHint: '該資料夾暫無已下載漫畫',
  lanLibEmpty: '服務端暫無已下載漫畫',
  scanServerDir: '掃描服務端目錄',
  lanSearchHint: '篩選區域網路書庫標題、作者或標籤...',
  formatAll: '全部格式',
  formatFolder: '資料夾',
  formatZip: 'ZIP/CBZ',
  sortLatestScan: '最新掃描',
  sortBySize: '依體積',
  sortByPages: '依頁數',
  sortByTitle: '依標題',
  lanLibNoMatch: '未找到匹配的區域網路書庫作品',
  serverDlQueueEmpty: '服務端下載佇列為空',
  serverDlMetaTpl: '{status} · {progress}% · {done}/{total} 頁',
  taskStatusRunningTpl: '下載中 · {pct}% ({done}/{total}頁)',
  taskFetchingChapter: '正在取得章節圖片...',
  taskQueuedWaiting: '排隊等待中',
  taskPausedTpl: '已暫停 · {done}/{total}頁',
  taskFailedTpl: '失敗: {err}',
  taskCompleted: '已完成',
  taskCancelled: '已取消',
  pause: '暫停',
  resumeAction: '繼續',
  badgePreparing: '準備中',
  badgeDownloadingTpl: '下載 {pct}%',
  badgeFailed: '下載失敗',
  badgePaused: '已暫停',
  badgeChaptersPagesTpl: '{chapters}話 · {pages}P',
  readerNoImagesErr: '未取得到章節圖片，請檢查網路或切換線路後重試',
  readerAutoPaused: '已暫停自動閱讀',
  readerAutoScrollOn: '已開啟自動捲動',
  readerAutoFlipOn: '已開啟定時翻頁',
  readerModeVerticalBanner: '條漫模式 · 上下連續捲動',
  readerModeLtrBanner: '左→右模式 · 點擊右側、滑動或按方向鍵翻下一頁',
  readerModeRtlBanner: '日漫模式 · 點擊左側、滑動或按方向鍵翻下一頁',
  readerModeDoubleBanner: '雙頁模式 · 適合寬螢幕、平板或橫向跨頁閱讀',
  readerFirstPageWithPrev: '已到第 1 頁 · 可切換上一話',
  readerFirstPage: '已經是第 1 頁',
  readerLastPageWithNext: '已到本話末頁 · 點擊「下一話」繼續',
  readerLastPage: '已經是最後一頁',
  readerThumbsTitleTpl: '快速跳頁 (共 {count} 頁)',
  readerChaptersTitleTpl: '章節目錄 ({count})',
  readerCurrent: '目前',
  readerBookmarksTitleTpl: '本漫書籤 ({count})',
  readerBookmarkNoteHintTpl: '為第 {page} 頁新增備註（可選）...',
  readerBookmarkUpdated: '已更新本頁書籤備註',
  readerBookmarkSavedTpl: '已儲存第 {page} 頁書籤',
  readerUpdate: '更新',
  readerEmptyBookmarks: '暫無書籤，可在上方輸入備註儲存目前頁',
  readerSettingsTitle: '閱讀器設定',
  readerBackdrop: '畫布背景色',
  readerBgObsidian: '深海',
  readerBgBlack: '純黑',
  readerBgPaper: '暖紙',
  readerDoubleRtl: '雙頁日漫方向 (右→左)',
  readerDoubleCoverOffset: '雙頁封面單獨成頁',
  readerPageGapTpl: '條漫頁間距 ({gap}px)',
  readerAutoSpeedTpl: '自動閱讀速度 ({speed})',
  readerAutoSpeedSub: '條漫自動捲動 / 單雙頁定時翻頁',
  readerViewBookmarks: '查看本漫書籤與備註',
  readerBookmarksCountUnitTpl: '{count} 條',
  readerPreloadCount: '預載張數',
  readerPreloadSub: '閱讀時背景提前解密後續頁面',
  readerDragLockTitle: '拖曳區域鎖定',
  readerDragLockSub: '放大後限制在邊界內並鎖定單軸拖動，避免拖偏畫面',
  readerSideInsetPortraitTpl: '直向 / 窄窗左右留白 ({pct}%)',
  readerSideInsetLandscapeTpl: '橫向 / 寬窗左右留白 ({pct}%)',
  commentBlockedBannerTpl: '已屏蔽評論（命中：{keyword}）',
  commentBlockedReveal: '暫時查看',
  commentReplyBlockedTpl: '已屏蔽 1 則回覆（命中：{keyword}），點擊查看',
  commentBlockActionTitle: '屏蔽評論',
  commentBlockReplyActionTitle: '屏蔽回覆',
  commentBlockActionMessage: '屏蔽後，此內容及其他相同或相似的洗版廣告將自動折疊。',
  commentBlockContentOption: '屏蔽此內容（含相同洗版）',
  commentBlockExtractOption: '擷取關鍵詞屏蔽…',
  commentBlockUserOptionTpl: '屏蔽此使用者（{user}）',
  commentBlockExtractTitle: '編輯屏蔽關鍵詞',
  commentBlockExtractHint: '可保留廣告詞、連結或聯絡方式，屏蔽同類洗版',
  commentBlockAddConfirm: '加入屏蔽',
  commentBlockedRehide: '重新折疊',
  commentBlockedUnblock: '取消屏蔽',
  commentBlockedRevealedTpl: '已暫時展開 · 命中：{keyword}',
  commentBlockAddedHint: '已屏蔽並折疊相同洗版',
  sectionCommentBlock: '評論關鍵詞屏蔽',
  commentBlockPlaceholder: '輸入劇透、廣告或不想看到的關鍵詞...',
  commentBlockEmptyTitle: '暫未設定評論屏蔽詞',
  commentBlockEmptySub: '命中的評論與樓中樓回覆將自動折疊；也可在評論區直接點擊屏蔽洗版廣告',
  commentBlockClearConfirmTitle: '清空評論屏蔽詞',
  commentBlockClearConfirmMsgTpl: '確認清空全部 {count} 個評論屏蔽詞嗎？',
  sectionAppLock: '隱私與安全鎖',
  appLockTitle: '生物辨識 App 鎖',
  appLockSub: '啟用後冷啟動及從背景返回逾時需驗證指紋 / 臉部或鎖屏密碼',
  appLockTimeoutLabel: '背景自動鎖定',
  appLockTimeoutImmediate: '立即',
  appLockTimeout30s: '30秒',
  appLockTimeout1m: '1分鐘',
  appLockTimeout5m: '5分鐘',
  appLockUnavailableMsg: '目前裝置未啟用指紋、臉部或鎖屏密碼，無法開啟 App 鎖',
  appLockPromptReason: '驗證身分以解鎖 JMlis',
  appLockVerifyEnableReason: '驗證身分以開啟生物辨識 App 鎖',
  appLockVerifyDisableReason: '驗證身分以關閉生物辨識 App 鎖',
  appLockScreenTitle: 'JMlis 已鎖定',
  appLockScreenSubtitle: '請使用指紋、Face ID 或裝置鎖屏密碼解鎖繼續閱讀',
  appLockUnlockBtn: '解鎖進入',
  readerLoadFailed: '未能載入章節圖片',
  readerNextChapterBarTpl: '繼續閱讀下一話：{chapter}',
  readerNextChapterRtlTpl: '← 下一話：第 {index} 話',
  readerNextChapterLtrTpl: '下一話：第 {index} 話 →',
  readerBookmarkToggleRemoved: '已移除本頁書籤（長按可寫備註）',
  readerBookmarkToggleSavedTpl: '已收藏第 {page} 頁書籤（長按可寫備註）',
  readerPrevChapterBtn: '‹ 上一話',
  readerTocBtnTpl: '目錄 ({count})',
  readerNextChapterBtn: '下一話 ›',
  readerModeVertical: '條漫',
  readerModeLtr: '左→右',
  readerModeRtl: '日漫',
  readerModeDouble: '雙頁',
  readerImageRetry: '載入失敗，點擊重試',
  settingsTitle: '我的與設定',
  checkinAlreadyTitle: '今日已簽到',
  checkinSuccessTitle: '簽到成功',
  checkinFailedTitle: '簽到失敗',
  pinRequiredTitle: '需要 PIN 鎖驗證',
  enterPinUnlock: '輸入 PIN 解鎖',
  pairingSuccessTitle: '配對成功',
  connSuccessTitle: '連線成功',
  configImportedTitle: '已匯入設定',
  probeResultTitle: '探測結果',
  currentEffectiveAddrTpl: '{msg}\n目前生效位址：{url}',
  enterLanPinTitle: '輸入區域網路 PIN 碼',
  lanPinPromptTpl: '服務端（{url}）已開啟 PIN 鎖，請輸入 PIN 解鎖並取得存取 Token。',
  enterPinPlaceholder: '請輸入 PIN 碼',
  unlockAndConnect: '解鎖並連線',
  unlockFailedTitle: '解鎖失敗',
  pairingConnFailedTitle: '配對連線失敗',
  pairingConnFailedMsgTpl: '無法連線到配對位址（{urls}），已保留目前位址：\n{prev}\n\n請確認雙方裝置處於同一區域網路，且服務端防火牆已放行對應連接埠。',
  replaceWithImported: '仍替換為匯入位址',
  keepOriginalAddr: '保留原位址',
  importPairingTitle: '匯入區域網路配對串',
  importPairingPlaceholder: '貼上 jmlis://connect?... 或 http://IP:8800',
  importAndConnect: '匯入並連線',
  invalidFormatTitle: '格式無效',
  invalidPairingMsg: '請貼上配對頁複製的 jmlis://connect?... 配對串或完整 http 位址。',
  alreadyLatestTitle: '已是最新版本',
  alreadyLatestMsgTpl: '目前版本 v{cur} 已是最新（遠端最新：{tag}）。',
  checkUpdateFailedTitle: '檢查更新失敗',
  cannotOpenBrowserTitle: '無法開啟瀏覽器',
  manualVisitRepoTpl: '請手動造訪專案倉庫：\n{url}',
  statusProbing: '探測中...',
  statusLanCompactMsTpl: '區域網路 {ms}ms',
  statusLanCompact: '已連區域網路',
  statusLanFullMsTpl: '已連線區域網路 · {ms}ms',
  statusLanFull: '已連線區域網路',
  statusNeedPin: '需 PIN 解鎖',
  statusLanUnreachable: '區域網路未連通',
  statusDirectCompact: '直連',
  statusDirectFull: '直連模式',
  coinLabelTpl: '金幣 {coin} · {channel}',
  channelLanSync: '區域網路同步',
  channelDirectSession: '直連工作階段',
  checkingIn: '簽到中...',
  dailyCheckin: '每日簽到',
  dailyCalendar: '簽到日曆',
  logout: '登出',
  notLoggedInTitle: '未登入 JM 帳號',
  notLoggedInDesc: '支援直連與區域網路模式登入',
  sectionHybridMode: '混合模式策略',
  prefAuto: '自動切換',
  prefLanOnly: '僅區域網路',
  prefDirectOnly: '僅直連',
  lanConnectedDesc: '已連線區域網路服務端（支援進度同步、發表評論與伺服器快取）',
  lanPinDesc: '區域網路服務端已開啟 PIN 鎖，請配對或驗證 PIN Token',
  lanUnreachableDesc: '目前強制區域網路模式，但未探測到服務端連通',
  directPinDesc: '偵測到區域網路服務端已開啟 PIN 鎖，完成解鎖後即可切入區域網路模式',
  directDesc: '目前為直連禁漫模式（支援登入、收藏與簽到）',
  sectionLanAddress: '區域網路服務端位址',
  connectedLatencyTpl: '● 已連通 ({ms}ms)',
  connectedNoLatency: '● 已連通',
  addressLabel: '位址',
  tokenLabel: 'Token',
  tokenPlaceholder: '可選（開啟 PIN 時填寫）',
  probingConnection: '正在探測連線...',
  saveAndProbe: '儲存並探測連線',
  scanPairingQr: '掃碼配對區域網路服務端',
  scanPairingQrSub: '掃描電腦端或服務端設定頁中的配對二維碼一鍵連線',
  pastePairingUri: '貼上配對串快速匯入',
  pastePairingUriSub: '從電腦端或服務端設定頁複製 jmlis:// 配對串一鍵填入',
  desktopLanPairingTitle: '手機掃碼配對（區網共享）',
  desktopLanPairingConnectedHint: '手機端開啟 JMlis「我的與設定 → 區網 → 掃碼配對」，掃描下方 QR 碼即可同步進度並存取本機書庫。',
  desktopLanPairingOfflineHint: '目前未連線區網伺服器。如需手機掃碼同步進度與共享書庫，請先執行專案根目錄的 start-panel.bat 啟動本機伺服器（或填寫 NAS 伺服器位址），連通後將在此自動顯示配對 QR 碼。',
  desktopProbeLocalhostBtn: '探測本機 127.0.0.1:8800',
  desktopCopyPairingUri: '複製配對串',
  desktopPairingCopied: '已複製配對串',
  desktopRefreshQr: '重新整理 QR 碼',
  desktopLanAddressesLabel: '區網位址',
  statusHostSharingCompact: '區網共享中',
  statusDesktopSyncCompact: '已連電腦',
  statusDesktopSyncCompactMsTpl: '電腦 · {ms}ms',
  statusDesktopSyncFull: '已連線電腦同步',
  statusDesktopSyncFullMsTpl: '已連電腦 · {ms}ms',
  desktopSyncConnectedDesc: '已連線電腦用戶端（自動雙向同步歷史/書籤/書單/追漫並共享電腦離線書庫；線上瀏覽維持直連）',
  desktopLanHostSectionTitle: '本機區網共享（手機掃碼直連電腦）',
  desktopLanHostToggleTitle: '開啟本機區網服務',
  desktopLanHostRunningSubTpl: '正在監聽埠 {port} · 無需啟動 Python / start-panel.bat',
  desktopLanHostStoppedSub: '開啟後產生配對 QR 碼，手機掃碼即可同步進度並共享本機離線書庫',
  desktopLanHostRunningHint: '手機開啟 JMlis「我的與設定 → 區網 → 掃碼配對」，掃描下方 QR 碼即可連線本機（雙向同步歷史/書籤/書單/追漫/標籤，並存取電腦已下載離線漫畫）。',
  desktopLanHostStoppedHint: '開啟上方開關後，電腦用戶端會直接內建輕量區網服務並立即顯示 QR 碼，無需安裝 Python 或額外執行 start-panel.bat。',
  desktopLanHostFirewallTip: '若手機掃碼無法連通，請確認處於同一 Wi-Fi 並在 Windows 防火牆中允許 JMlis 私人網路連入存取。',
  desktopLanHostPortLabel: '監聽埠',
  desktopLanHostPinLabel: '存取 PIN',
  desktopLanHostPinPlaceholder: '留空則區網內免密配對（可選）',
  desktopLanHostApplyBtn: '套用埠 / PIN',
  desktopLanHostSharedCountTpl: '已共享 {count} 本本機離線漫畫',
  desktopLanHostLastSyncTpl: '最近同步：{time}（{ip}）',
  desktopExternalLanSectionTitle: '連線外部區網伺服器（NAS / 獨立伺服器）',
  desktopLanHostPortInvalidMsg: '請輸入 1024–65535 之間的有效埠號',
  desktopStorageSectionTitle: '下載與儲存',
  offlineDirTitle: '漫畫離線下載目錄',
  offlineDirBadgeDefault: '預設',
  offlineDirBadgeCustom: '自訂',
  offlineDirDefaultFallback: '系統「文件」目錄 / offline',
  offlineDirStatsTpl: '已快取 {albums} 本漫畫 · 約 {size}',
  offlineDirEmptySub: '目前目錄暫無離線漫畫 · 可選擇 D/E 槽等任意目錄',
  offlineDirChangeBtn: '更改目錄',
  offlineDirOpenBtn: '開啟目錄',
  offlineDirResetBtn: '恢復預設',
  offlineDirPickerTitle: '選擇漫畫離線下載目錄',
  offlineDirConfirmTitle: '更改漫畫下載目錄',
  offlineDirResetConfirmTitle: '恢復預設下載目錄',
  offlineDirConfirmMsgTpl: '目前目錄已存在離線漫畫：\n{old}\n\n目標目錄：\n{next}\n\n是否將現有漫畫一併遷移到新目錄？',
  offlineDirMigrateAndSwitch: '遷移現有漫畫並切換',
  offlineDirSwitchOnly: '僅切換目錄（不遷移）',
  offlineDirMigratingTitle: '正在遷移離線漫畫...',
  offlineDirMigratingSub: '跨磁碟複製可能需要數秒至數分鐘，請勿關閉程式',
  offlineDirMigratedDoneTpl: '已遷移 {files} 個檔案並切換至：{path}',
  offlineDirMigratedCleanupWarnTpl: '已遷移 {files} 個檔案至新目錄，但有 {count} 個舊檔案因被佔用未能刪除，可稍後手動清理',
  offlineDirSwitchedDoneTpl: '下載目錄已切換至：{path}',
  offlineDirSameNotice: '所選目錄與目前目錄相同',
  offlineDirActiveDownloadsErr: '目前有正在進行的下載任務，請先暫停或等待完成後再更改目錄',
  offlineDirNestedPathErr: '目標目錄不能與目前目錄互為父子目錄，請選擇其他位置',
  offlineDirInvalidTargetErr: '所選目錄不可寫或無法存取，請更換其他路徑',
  offlineDirOpenFailed: '無法開啟該目錄',
  customHiddenCoverTitle: '隱藏封面樣式',
  customHiddenCoverDefaultSub: '目前使用：預設簡約封面（未設定自訂圖片）',
  customHiddenCoverCustomSub: '目前使用：自訂隱藏封面',
  customHiddenCoverPickBtn: '選擇圖片',
  customHiddenCoverResetBtn: '恢復預設',
  customHiddenCoverPickerTitle: '選擇自訂隱藏封面圖片',
  customHiddenCoverSaved: '已更新自訂隱藏封面',
  customHiddenCoverCleared: '已恢復預設隱藏封面',
  customHiddenCoverInvalidErr: '所選圖片無效或超過 20 MB，請重新選擇',
  sectionAppProxy: '應用網路代理（直連模式）',
  enableAppProxy: '啟用應用代理',
  proxyOnSubTpl: '已開啟：{scheme}://{host}:{port}（內網自動直連）',
  proxyReadyOffSub: '已關閉（目前直連，已填代理設定已保留）',
  proxyIncompleteSub: '請先填寫完整代理位址與連接埠後再開啟',
  incompleteConfigTitle: '未填寫完整設定',
  incompleteProxyMsg: '請先填寫完整有效的代理位址與連接埠（如 http://127.0.0.1:7890 或 socks5://127.0.0.1:7891）後再開啟代理開關。',
  proxyAddressLabel: '代理位址',
  usernameLabel: '使用者名稱',
  optionalNoAuth: '可選（無驗證留空）',
  passwordLabel: '密碼',
  optionalAutoEscape: '可選（自動處理特殊字元）',
  testingProxy: '正在測試代理連通性...',
  testProxyConn: '測試代理連通',
  cannotTestTitle: '無法測試',
  cannotTestProxyMsg: '請先填寫完整有效的代理位址與連接埠（如 http://127.0.0.1:7890 或 socks5://127.0.0.1:7891）後再測試。',
  testPassTitle: '測試通過',
  testFailTitle: '連通失敗',
  saveProxyConfig: '儲存代理設定',
  invalidProxyTitle: '代理位址格式無效',
  invalidProxyMsg: '請使用 http://IP:連接埠 或 socks5://IP:連接埠（需包含 1-65535 有效連接埠），或 http://使用者名稱:密碼@代理IP:連接埠。',
  proxySavedTitle: '代理設定已儲存',
  proxySavedOnMsgTpl: '已啟用代理：{scheme}://{host}:{port}',
  proxySavedOffMsg: '設定已儲存；目前代理開關為關閉狀態（仍走直連）。',
  proxyFooterNote: '支援 HTTP（含 Basic/Digest 帳密驗證）與 SOCKS5 代理，也支援直接貼上 http://使用者名稱:密碼@代理IP:連接埠；關閉開關將恢復直連並保留設定。LAN 服務端與內網位址自動直連。',
  sectionDirectDomains: '直連節點測速與置頂',
  directApiDomainsLabel: '直連 API 節點',
  directImageDomainsLabel: '直連圖床 CDN',
  probeDirectDomainsBtn: '一鍵測速直連節點',
  probingDirectDomainsBtn: '正在測速節點...',
  resetDirectDomainsBtn: '恢復預設自動調度',
  pinFastestNodes: '按最快置頂',
  pinNode: '置頂',
  primaryNodeBadge: '目前優先',
  nodeUnreachable: '不可達',
  directDomainsNote: '僅作用於直連模式，置頂順序會儲存在本機；若目前優先節點不可用仍會自動回退備選節點。',
  refreshOfficialDomainsBtn: '重新整理官方分流並測速',
  addCustomDomainBtn: '新增自訂網域',
  customDomainInputTitle: '新增自訂節點網域',
  customDomainInputHint: '例如 www.cdnhth.net',
  customDomainTag: '自訂',
  customDomainAdded: '自訂網域已新增並參與調度',
  customDomainRemoved: '已刪除自訂網域',
  customDomainInvalid: '請輸入有效的網域（如 www.cdnhth.net）',
  mediaCacheSectionTitle: '媒體快取與首屏快照',
  mediaCacheStatsTpl: '封面 {covers} 張 · 章節頁 {pages} 張 · 共 {mb} MB',
  mediaCacheEmpty: '暫無快取檔案',
  clearMediaCacheBtn: '清理快取與快照',
  clearMediaCacheDone: '已清理媒體快取與首屏快照（不影響離線下載）',
  sectionBlockedTags: '黑名單',
  blockedTagsPlaceholder: '輸入關鍵詞，如 重口、#NTR...',
  blockedPlaceholderTag: '輸入標籤名，如 重口、NTR...',
  blockedPlaceholderAuthor: '輸入要屏蔽的作者名...',
  blockedPlaceholderTitle: '輸入要屏蔽的標題關鍵詞...',
  blockedTagsEmpty: '目前未設定屏蔽詞（連入區域網路後將自動跨端同步）',
  blockedScopeAll: '全部',
  blockedScopeTag: '僅標籤',
  blockedScopeAuthor: '僅作者',
  blockedScopeTitle: '僅標題',
  blockedScopeTagShort: '標籤',
  blockedScopeAuthorShort: '作者',
  blockedScopeTitleShort: '標題',
  blockedExact: '精確',
  blockedMatchExactLabel: '精確比對',
  blockedMatchContainsLabel: '包含比對',
  blockedComposerHint: '本次新增',
  blockedRuleCountTpl: '{count} 條規則',
  blockedEditRuleTitleTpl: '編輯規則「{term}」',
  blockedEditRuleDesc: '每條黑名單可獨立設定比對範圍與精確度',
  blockedDeleteRule: '移除此規則',
  blockedClearConfirmTitle: '清空黑名單',
  blockedClearConfirmMsgTpl: '確定清空全部 {count} 條黑名單規則嗎？',
  blockedEmptyTitle: '暫無黑名單規則',
  blockedEmptySub: '可依標籤、作者、標題或全域單獨新增，連入區網自動同步',
  blockedClearAll: '清空全部',
  blockedEnrichLabel: '自動補全列表標籤',
  blockedEnrichDesc: '存在屏蔽詞時背景低頻補全缺失的列表標籤（帶持久化快取與限流熔斷，無屏蔽詞不請求）',
  blockedSyntaxHint: '支援自動去 # 號、簡繁互通與 tag:/author:/title:/=精確 前綴；短英文詞（如 AI、BL、NTR）依詞邊界比對防誤殺；不會隱藏收藏與書架。',
  tagsBlockOption: '加入內容屏蔽',
  tagsBlockOptionDesc: '在首頁、探索與搜尋列表中自動隱藏含此標籤的作品',
  tagsBlockAddedTpl: '已加入屏蔽：{rule}',
  tagsBlockRemovedTpl: '已移出屏蔽：{rule}',
  albumBlockedBannerTitleTpl: '此作品命中屏蔽規則「{rule}」',
  albumBlockedBannerDesc: '已為你摺疊閱讀與下載入口。若確認需要查看，可點擊下方按鈕暫時展開。',
  albumBlockedReveal: '仍要查看',
  albumQuickBlock: '屏蔽標籤/作者',
  albumQuickBlockTitle: '快速屏蔽本作品標籤或作者',
  albumQuickBlockAuthors: '作者',
  albumQuickBlockTags: '標籤',
  sectionLocalFavoriteTags: '本地收藏標籤',
  localFavoriteTagsPlaceholder: '輸入常用標籤，如 全彩、單行本...',
  localFavoriteTagsEmpty: '目前未設定本地收藏標籤（未登入也可用，並支援區域網路跨端同步）',
  localFavCountTpl: '{count} 個標籤',
  localFavEmptyTitle: '暫無本地收藏標籤',
  localFavEmptySub: '未登入也可儲存常用檢索標籤，連入區網自動同步',
  tagsPanelTitle: '我的收藏標籤',
  tagsCloudSection: '雲端收藏標籤',
  tagsLocalSection: '本地收藏標籤',
  tagsCloudBadgeTpl: '雲端 {count}',
  tagsLocalBadgeTpl: '本地 {count}',
  tagsManage: '管理',
  tagsRefresh: '重新整理雲端',
  tagsLoginHint: '登入禁漫帳號後可同步原版雲端收藏標籤',
  tagsGoLogin: '去登入',
  tagsCloudEmpty: '雲端暫無收藏標籤',
  tagsLocalEmpty: '暫無本地收藏標籤，點右上角管理即可新增',
  tagsAddPlaceholder: '新增本地收藏標籤...',
  tagsCopyToLocal: '存一份到本地',
  tagsCopyToCloud: '同步到雲端',
  tagsCollectTag: '收藏標籤',
  tagsCollectedTag: '已收藏標籤',
  tagsSheetTitleTpl: '收藏標籤 #{tag}',
  tagsCloudOption: '雲端收藏（禁漫帳號）',
  tagsCloudOptionDesc: '同步到禁漫原版帳號，含標籤更新時間統計',
  tagsLocalOption: '本地收藏（跨端同步）',
  tagsLocalOptionDesc: '未登入/離線可用，連入區域網路自動跨端同步',
  tagsSearchThisTag: '依此標籤搜尋漫畫',
  tagsToastCloudAdded: '已新增到雲端收藏標籤',
  tagsToastCloudRemoved: '已從雲端收藏標籤移除',
  tagsToastLocalAdded: '已新增到本地收藏標籤',
  tagsToastLocalRemoved: '已從本地收藏標籤移除',
  sectionAppearanceAndAbout: '語言、外觀與關於',
  settingsTabAccount: '我的',
  settingsTabBlacklist: '黑名單與標籤',
  settingsTabAppearance: '外觀與閱讀',
  settingsTabLan: '區域網路',
  settingsTabProxy: '代理',
  sectionUpdatesAndAbout: '更新與關於',
  sectionInterfaceSettings: '介面與隱私',
  sectionReaderDefaults: '閱讀器預設',
  languageTitle: '介面語言',
  langZhHans: '简中',
  langZhHant: '繁中',
  langEn: 'English',
  remoteConvTitle: '漫畫內容繁轉簡',
  remoteConvSub: '將 JM 伺服器回傳的繁體標題、簡介、標籤與評論轉為簡體中文',
  remoteConvAuto: '跟隨語言',
  remoteConvAlways: '始終轉簡',
  remoteConvOff: '保持原文',
  themeTitle: '外觀主題',
  themeSystem: '跟隨系統',
  themeLight: '淺色',
  themeDark: '深色',
  coverPrivacyTitle: '封面隱私模式',
  coverPrivacySub: '模糊模式支援點擊封面臨時預覽',
  coverShow: '顯示',
  coverBlur: '模糊',
  coverHide: '隱藏',
  gridColumnsTitle: '作品網格欄數',
  gridColumnsSub: '作用於列表與書架頁；3 欄及以上時隱藏排行與 ID 角標，保留分類標籤',
  gridColumnsAuto: '自動',
  gridColumns2: '2 欄',
  gridColumns3: '3 欄',
  gridColumns4: '4 欄',
  defaultReaderModeTitle: '預設閱讀模式',
  readerPreloadTitle: '閱讀器預載頁數',
  readerPreloadSettingsSub: '提前下載並解密後續頁面，減少翻頁等待',
  autoCheckUpdatesTitle: '啟動時自動檢查更新',
  autoCheckUpdatesSub: '自動檢索 GitHub Releases 最新版本並提示更新',
  checkAppUpdateTitle: '檢查應用程式更新',
  checkingUpdatesSub: '正在檢索 GitHub Releases...',
  newVersionFoundSubTpl: '發現新版本 {tag}，點擊下載並安裝',
  checkUpdateIdleSub: '從 GitHub Releases 檢查並下載最新版本',
  newVersionBadge: '新版本',
  aboutSubtitleTpl: 'v{ver} · 好用請給作者點個 Star ~',
  starBtn: '去點 Star',
  dailyCalendarFallback: '每日簽到日曆',
  dailyStreakTpl: '本月已打卡 {days} 天',
  dailyProgressTpl: '進度 {progress}',
  daily3DaysTpl: '滿3天 +{coin}金幣/+{exp}經驗',
  daily7DaysTpl: '滿7天 +{coin}金幣/+{exp}經驗',
  dailyBonusChar: '獎',
  dailyCheckedToday: '今日已完成打卡',
  dailyCheckinNow: '立即打卡簽到',
  qrTitle: '掃碼配對',
  qrHint: '將鏡頭對準電腦端或服務端「設定 → 區域網路配對」中的二維碼',
  qrInvalid: '未識別到 JMlis 配對二維碼，請對準設定頁中的配對二維碼',
  qrImageNotFound: '所選圖片中未識別到有效的 JMlis 配對二維碼',
  qrImageParseFailed: '解析圖片二維碼失敗，請直接對準二維碼或使用手動貼上',
  qrNoPermissionTitle: '未獲得相機權限',
  qrUnsupportedTitle: '目前裝置不支援相機掃碼',
  qrFailedTitle: '相機啟動失敗',
  qrNoPermissionMsg: '請在系統設定中允許 JMlis 存取相機，或點擊下方從相簿識別配對二維碼。',
  qrUnsupportedMsg: '可以使用下方「從相簿識別二維碼」，或返回設定頁手動貼上配對串。',
  qrAnalyzing: '正在識別圖片...',
  qrPickFromAlbum: '從相簿識別二維碼',
  updateCachedReady: '已快取新版安裝包，可直接安裝',
  updatePartialKeptTpl: '已保留 {bytes} 進度，可繼續下載',
  updateResuming: '正在從斷點繼續下載...',
  updateDownloadingFromGh: '正在從 GitHub Releases 下載安裝包...',
  updateContinueDownload: '正在繼續下載安裝包...',
  updateRetryWaitTpl: '網路波動，{sec} 秒後自動第 {attempt}/{max} 次續傳...',
  updateDownloadedOpening: '下載完成，正在喚起系統安裝程式...',
  updateFailedKeptTpl: '已保留 {bytes} 進度，點擊下方按鈕可繼續下載',
  updateCopiedLink: '無法喚起瀏覽器，已將下載連結複製到剪貼簿',
  updateFoundTitleTpl: '發現新版本 {tag}',
  updateVersionMetaTpl: '目前 v{cur} → 最新 {tag}',
  updatePublishedAtTpl: '發佈於 {date}',
  updateEmptyBody: '本次發佈暫無詳細更新說明，建議更新至最新版本以獲得更佳體驗。',
  updateProgressPctTpl: '正在下載安裝包 {pct}%',
  updateProgress: '正在下載安裝包...',
  updateKeptPctTpl: '已保留下載進度 {pct}%',
  updateKeptProgress: '已保留部分下載進度',
  updateCancelDownload: '取消下載',
  updateOpeningInstaller: '正在開啟安裝程式...',
  updateInstallNow: '立即安裝更新',
  updateResumePctTpl: '繼續下載 ({pct}%)',
  updateResume: '繼續下載',
  updateDownloadAndInstall: '下載並安裝',
  updateGoGithub: '前往 GitHub 下載',
  updateOpenInBrowser: '瀏覽器開啟',
  updateIgnoreVersion: '忽略此版本',
  desktopSectionTitle: '桌面視窗與快速鍵',
  desktopHotkeyTitle: '全域喚醒 / 老闆鍵',
  desktopHotkeySub: '背景一鍵喚起並聚焦，前景再按立即隱入系統匣',
  desktopHotkeyDialogTitle: '設定全域喚醒熱鍵',
  desktopHotkeyDialogHint: '請按下包含 Ctrl / Alt / Shift 的組合鍵',
  desktopHotkeyNeedMod: '請至少包含 Ctrl、Alt、Shift 或 Win 中的一個修飾鍵',
  desktopHotkeyResetDefault: '恢復預設',
  desktopHotkeySaveFailed: '該熱鍵可能已被其他程式佔用，請嘗試其他組合',
  desktopMinimizeToTrayTitle: '關閉視窗時最小化到系統匣',
  desktopMinimizeToTraySub: '關閉後仍在背景常駐，隨時透過熱鍵或圖示喚醒',
  desktopAlwaysOnTopTitle: '視窗始終置頂',
  desktopAlwaysOnTopSub: '將 JMlis 保持在其他應用視窗上方',
  desktopResetWindowTitle: '重設視窗大小與位置',
  desktopResetWindowSub: '恢復預設 1180×780 置中視窗',
  desktopResetWindowDone: '已重設視窗尺寸與位置',
  desktopOpenFolder: '開啟所在資料夾',
  desktopDownloadUpdate: '下載更新包',
  desktopQuickSearchTip: '全域檢索 (Ctrl+K)',
  desktopPrivacyTip: '切換隱藏封面',
  desktopPinTip: '視窗置頂',
  desktopMinimizeTip: '最小化',
  desktopMaximizeTip: '最大化',
  desktopRestoreTip: '還原',
  desktopCloseTip: '關閉',
  desktopTrayShowHide: '顯示 / 隱藏 JMlis',
  desktopTrayQuit: '退出 JMlis',
  gridColumns5: '5 列',
  gridColumns6: '6 列',
);

const AppStrings _en = AppStrings(
  tabHome: 'Discover',
  tabExplore: 'Charts',
  tabLibrary: 'Library',
  tabSettings: 'Me',
  ok: 'OK',
  cancel: 'Cancel',
  close: 'Close',
  done: 'Done',
  save: 'Save',
  create: 'Create',
  delete: 'Delete',
  retry: 'Retry',
  reload: 'Reload',
  clearAll: 'Clear All',
  add: 'Add',
  back: 'Back',
  selectPlaceholder: 'Select',
  prevPage: 'Prev',
  nextPage: 'Next',
  jump: 'Go',
  pageNumberTpl: 'Page {page}',
  loadFailedTpl: 'Load failed: {msg}',
  featuredComic: 'Featured',
  anonymousReader: 'Anonymous',
  anonymous: 'Anonymous',
  spoiler: 'Spoiler',
  emptyComment: '(Empty comment)',
  viewAlbumTpl: 'View JM{id} →',
  reply: 'Reply',
  previewCover: 'Peek cover',
  blurCover: 'Blur cover',
  resume: 'Resume',
  login: 'Sign In',
  loginSheetTitle: 'Sign in to JM Account',
  loginChannelLan: 'LAN Server Login',
  loginChannelDirect: 'Direct App Channel',
  loginChannelTpl: 'Channel: {channel} (cloud favorites & check-in)',
  usernameOrEmail: 'Username or email',
  password: 'Password',
  rememberCredentials: 'Remember credentials',
  rememberCredentialsHint: 'Encrypted in system keystore so you don\'t have to re-enter after signing out',
  enterCredentials: 'Enter username and password',
  modeLan: 'LAN',
  modeDirect: 'Direct',
  modeDesktopSync: 'PC Sync',
  homeTitle: 'Curated Gallery',
  homeFeaturedTpl: 'Featured: {title}',
  homeSubtitle: 'Translucent Glass Controls · Warm Reading Canvas',
  homeSearchHint: 'Search titles, JM ID, authors, or tags...',
  continueReading: 'Continue Reading',
  pageShortTpl: 'p.{page}',
  viewMore: 'See All',
  sectionSwipeHintTpl: '{count} titles · Scroll',
  latestUpdates: 'Latest Updates',
  fallbackCategoryTitle: 'Category',
  totalWorksTpl: '{count} titles',
  noMoreOnPage: 'No more titles on this page',
  emptyCategory: 'No titles in this category',
  exploreTitle: 'Charts & Genres',
  exploreTabRanking: 'Ranking',
  exploreTabFilter: 'Filter',
  exploreTabWeek: 'Weekly',
  exploreTabForum: 'Forum',
  rankDay: 'Daily',
  rankWeek: 'Weekly',
  rankMonth: 'Monthly',
  rankAll: 'All-Time',
  rankLikes: 'Most Liked',
  rankLatest: 'Latest',
  searchTypeAll: 'All',
  searchTypeAuthor: 'Author',
  searchTypeTag: 'Tag',
  searchTypeWork: 'Series',
  searchTypeActor: 'Character',
  timeAll: 'All',
  timeToday: 'Today',
  timeWeek: 'Week',
  timeMonth: 'Month',
  orderMostViewed: 'Most Viewed',
  orderMostLiked: 'Most Liked',
  orderLatest: 'Latest',
  orderPages: 'Pages',
  orderRating: 'Rating',
  orderComments: 'Comments',
  orderViewShort: 'Views',
  orderLikeShort: 'Likes',
  exploreSearchHint: 'Search title, JM ID, author, tag...',
  directAlbumJumpTpl: 'Open directly: JM{id}',
  missingAlbumBannerTpl: 'JM{id} was not found. Showing keyword search results instead.',
  allSubCategories: 'All Sub-tags',
  tagBlocksTitle: 'Tag Blocks',
  tagBlocksDefaultTitle: 'Featured Tags',
  officialHotTagsTitle: 'Hot Searches',
  directFilterTip: 'Direct mode uses APP API; switch to LAN mode for sub-tags and rating/comment sorting',
  selectWeekIssue: 'Select Issue',
  weekIssueTpl: 'Issue #{id}',
  exploreEmptyResults: 'No matching titles found',
  exploreBlockedAllTpl: 'All {count} titles on this page were hidden by blocked tags',
  searchShortQueryEmpty: 'JM requires at least 2 characters for general search; single-character queries only work in Author search.',
  rankingCosplayTimeEmpty: 'JM upstream Cosplay has no Day/Week/Month data; switch to Latest, Most Liked, or All-Time',
  chooseCloudFolder: 'Choose Cloud Folder',
  defaultCloudFolder: 'Default Folder (All)',
  manageCloudFav: 'Manage Cloud Favorites',
  moveToOtherCloudFolder: 'Move to another cloud folder',
  removeFav: 'Remove Favorite',
  chooseTargetCloudFolder: 'Select Target Cloud Folder',
  favOpFailed: 'Favorite action failed',
  chooseOfflineFolderTitle: 'Save to Offline Folder',
  chooseOfflineFolderHint: 'Adjustable anytime in "Library → Shelves → Downloaded"',
  uncategorizedDefault: 'Uncategorized (Default)',
  uncategorized: 'Uncategorized',
  queuedTitle: 'Added to Download Queue',
  alreadyQueuedTitle: 'Already in Queue',
  queuedBodyTpl: 'Added {count} chapter(s) to the offline queue. Downloads continue in background; check progress in "Library → Shelves → Downloaded".',
  alreadyQueuedBody: 'Selected chapters are already queued or downloading.',
  serverDlCreated: 'Server Task Created',
  serverDlCreatedBodyTpl: 'Server download task #{id} added to queue',
  serverDlStartedBody: 'Server download started',
  serverDlCreateFailed: 'Failed to create download',
  newShelfTitle: 'New Local Shelf',
  enterShelfName: 'Enter shelf name',
  createAndJoin: 'Create & Add',
  renameFolder: 'Rename Folder',
  deleteFolder: 'Delete Folder',
  renameShelfTitle: 'Rename Local Shelf',
  enterNewName: 'Enter new name',
  addToLocalShelf: 'Add to Local Shelf',
  newPlus: '+ New',
  noShelvesHint: 'No shelves yet, tap "+ New" above',
  worksCountTpl: '{count} titles',
  readShelvesFailed: 'Failed to load shelves',
  selectCacheChapterTitle: 'Select Chapter to Cache Offline',
  chapterLabelTpl: 'Ch. {index} {name}',
  dlComicTitle: 'Download Comic',
  dlStatusActiveTpl: '{count} chapter(s) downloading in background (see "Library → Shelves → Downloaded")',
  dlStatusPausedTpl: '{count} chapter(s) paused or waiting to retry',
  dlStatusWithServer: 'Download offline to this device or queue on your LAN server',
  dlStatusDirect: 'Download decrypted chapters to your device for offline reading',
  pausePhoneDl: 'Pause Active Local Downloads',
  resumePhoneDlTpl: 'Resume / Retry Local Downloads ({count} ch.)',
  cancelIncompleteDl: 'Cancel Incomplete Tasks for This Title',
  downloadToPhone: 'Download Offline',
  downloadFirstChTpl: 'Download Ch. {index} Offline',
  selectChaptersToPhone: 'Choose Chapter to Download',
  downloadAllToPhoneTpl: 'Download All Offline ({count} ch.)',
  dlServerFolder: 'Download to Server · Image Folder',
  dlServerZip: 'Download to Server · ZIP Archive',
  dlServerCbz: 'Download to Server · CBZ Archive',
  dlServerCbzByChapter: 'Download to Server · Per-Chapter CBZ',
  dlServerPdf: 'Download to Server · PDF Document',
  dlServerLongImg: 'Download to Server · Long PNG',
  directCommentUnsupported: 'Comments unavailable in Direct mode',
  directCommentUnsupportedMsg: 'Direct mode is read-only for comments. Switch to LAN server mode to post or reply.',
  gotIt: 'Got It',
  replyToTpl: 'Reply @{user}',
  postCommentTitle: 'Write a Comment',
  commentPlaceholder: 'Write your comment (requires JM login on server)',
  containsSpoiler: 'Spoiler',
  send: 'Send',
  trackOpFailed: 'Follow action failed',
  copiedAlbumIdTpl: 'Copied ID: {id}',
  copiedIdTpl: 'Copied ID: {id}',
  tracking: 'Following',
  track: 'Follow',
  viewsCountTpl: '{count} views',
  likesCountTpl: '{count} likes',
  pagesUnitTpl: '{count}P',
  pubDateTpl: 'Published {date}',
  authorBadgeTpl: 'Author: {name}',
  workBadgeTpl: 'Series: {name}',
  actorBadgeTpl: 'Character: {name}',
  introTitle: 'Synopsis',
  noIntro: 'No synopsis available',
  singleChapterMetaTpl: 'Single ({pages}P)',
  multiChapterMetaTpl: '{count} ch. · {pages}P',
  pubTimeTpl: 'Published: {date}',
  updateTimeTpl: 'Updated: {date}',
  relatedComics: 'Related Titles',
  singleChapterCountTpl: '1 Chapter ({pages}P)',
  totalChaptersTpl: '{count} Chapters',
  viewAll: 'View All',
  reverseOrder: 'Desc',
  forwardOrder: 'Asc',
  noChapters: 'No chapters',
  pagesProgressTpl: '{done}/{total}P',
  downloading: 'Downloading',
  queued: 'Queued',
  paused: 'Paused',
  failed: 'Failed',
  offlineCached: 'Offline',
  singleChapterPageMetaTpl: 'Single · {pages}P',
  lastRead: 'Last Read',
  collapseChapters: 'Collapse',
  viewAllChaptersTpl: 'Show All ({count} ch.)',
  allCommentsTpl: 'All Comments ({count})',
  writeComment: 'Comment',
  noComments: 'No comments yet',
  downloadBtn: 'Download',
  chaptersDoneBatchTpl: '{done}/{total} ch.',
  tabIntro: 'Info',
  tabChaptersTpl: 'Chapters ({count})',
  tabCommentsTpl: 'Comments ({count})',
  continueReadingPageTpl: 'Resume (p.{page})',
  startReadingPagesTpl: 'Read ({pages}P)',
  startReading: 'Read',
  favorited: 'Cloud ✓',
  favorite: 'Cloud',
  defaultLocalFavShelfName: 'Local Favorites',
  localFavBtn: 'Local',
  localFavSavedCountTpl: 'Local·{count}',
  localFavAddedHint: 'Added to Local Favorites (long press for shelves)',
  localFavAddedDetailHint: 'Added to Local Favorites (tap again or long press for shelves)',
  localFavRemovedHint: 'Removed from Local Favorites',
  localFavRemovedStillInOthersTpl: 'Removed from Local Favorites (still in {count} other shelves)',
  libraryTitle: 'Library',
  libTabFav: 'Favorites',
  libTabShelves: 'Shelves',
  libTabTrackedCountTpl: 'Following ({count})',
  libTabTracked: 'Following',
  libTabBookmarks: 'Bookmarks',
  libTabHistory: 'History',
  libTabLanLib: 'Server Lib',
  libTabDownloads: 'Queue',
  newOfflineFolderTitle: 'New Offline Folder',
  enterFolderName: 'Enter folder name',
  deleteOfflineFolderTitle: 'Delete Offline Folder',
  deleteOfflineFolderMsgTpl: 'Delete "{name}"? Downloaded comics inside will move back to Uncategorized.',
  moveToFolderTitle: 'Move to Folder',
  deleteLocalShelfTitle: 'Delete Local Shelf',
  deleteLocalShelfMsgTpl: 'Delete "{name}"? Downloaded comic files will not be deleted.',
  chooseOfflineFolderShort: 'Choose Offline Folder',
  highSpeedCacheStarted: 'High-speed LAN caching started',
  alreadyInOfflineQueue: 'Already in Offline Queue',
  highSpeedCacheMsgTpl: 'Queued {count} chapter(s) of "{title}" via high-speed LAN transfer. Check progress in "Shelves → Downloaded".',
  alreadyInQueueMsg: 'Chapters for this title are already queued.',
  cacheFailed: 'Cache failed',
  localPdfAlertMsg: 'This item is a PDF document. Please open it with a PDF viewer or export it from the server.',
  lanActionMetaTpl: '{chapters} ch. · {mb} MB',
  cacheToPhoneHighSpeed: 'Cache Offline Locally (LAN)',
  viewOnlineDetail: 'View Online Details',
  readNowSingleTpl: 'Read Now ({label})',
  readChapterIdxTpl: 'Read Ch. {index}',
  readChapterNameTpl: 'Read · {name}',
  favLoginTitle: 'Sign in to Sync Cloud Favorites',
  favLoginDesc: 'Sign in to your JM account in either LAN or Direct mode to browse and manage favorites.',
  loginNow: 'Sign In',
  sessionExpiredTitle: 'Session Expired',
  sessionExpiredMessage: 'Your session has expired. Please sign in to your JM account again.',
  reloginNow: 'Sign In Again',
  favOrderTime: 'Date Added',
  favOrderUpdate: 'Date Updated',
  favLoadFailedTpl: 'Failed to load favorites: {msg}',
  favEmpty: 'No favorite comics yet',
  clearAllHistoryTitle: 'Clear Reading History',
  clearAllHistoryMsg: 'Clear all reading history? This cannot be undone.',
  clear: 'Clear',
  emptyHistory: 'No reading history yet',
  recentHistoryCountTpl: '{count} recent entries',
  historyLocalPrefix: 'Local · ',
  historyProgressTpl: '{prefix}Page {page} / {total}',
  chapterShortTpl: 'Ch.{chapter}',
  historyChapterProgressTpl: 'Ch.{chapter} / {total}',
  novelContinueReadingChapterTpl: 'Resume (Ch.{chapter})',
  novelLastRead: 'Last read',
  updateCheckDone: 'Update Check Complete',
  updateCheckFoundTpl: 'Checked {checked} titles: {updates} have new chapters!',
  updateCheckNoneTpl: 'Checked {checked} titles: no new chapters.',
  checkFailed: 'Check Failed',
  emptyTrackedHint: 'No followed titles yet.\nTap "Follow" on any comic detail page to track updates here.',
  trackedCountTpl: 'Following {count} titles',
  checking: 'Checking...',
  checkAllUpdates: 'Check Updates',
  syncCloudTracked: 'Sync Cloud Follows',
  cloudTrackedTitleTpl: 'JM Cloud Follows ({count})',
  cloudTrackedEmpty: 'No cloud serialization follows yet',
  cloudTrack: 'Cloud Follow',
  cloudTracking: 'Cloud Followed',
  cloudSyncedTpl: 'Synced {count} cloud follows locally',
  favContentComic: 'Comics',
  favContentNovel: 'Novels',
  shelfTypeAll: 'All',
  novelsTitle: 'Novels',
  novelTabAll: 'All Novels',
  novelTabFav: 'Novel Favs',
  novelSearchHint: 'Search novel title, author, or keyword...',
  novelEmpty: 'No novels found',
  novelEmptyFav: 'No favorited novels yet',
  novelLocalBadge: 'Novel',
  novelLoginNeeded: 'Log in to manage cloud novel bookmarks',
  novelFolderAll: 'All Favorites',
  novelFolderNew: 'New Folder',
  manageFolders: 'Manage',
  cloudFolderManagerTitle: 'Cloud Folder Manager',
  noCustomCloudFolders: 'No custom folders yet. Tap + to create one.',
  novelChaptersCountTpl: 'Chapters ({count})',
  novelRelated: 'Related Novels',
  novelComments: 'Comments',
  novelStatusEnded: 'Completed',
  novelStatusOngoing: 'Ongoing',
  novelToc: 'Chapters',
  novelPrevChapter: 'Previous',
  novelNextChapter: 'Next',
  novelEmptyContent: 'No text returned for this chapter (login or purchase may be required)',
  cloudFavAddedHint: 'Added to cloud favorites',
  cloudFavRemovedHint: 'Removed from cloud favorites',
  cloudFavMovedHint: 'Moved to target cloud folder',
  novelSwitchedSimp: 'Switched to Simplified',
  novelSwitchedTrad: 'Switched to Traditional',
  novelLangSimpShort: '简',
  novelLangTradShort: '繁',
  novelCodeTpl: 'JM-N{id}',
  creatorsTitle: 'Creators',
  creatorTabAuthors: 'Authors',
  creatorTabWorks: 'Works',
  creatorSearchAuthorHint: 'Search creators...',
  creatorSearchWorkHint: 'Search creator works...',
  creatorAllLangs: 'All Languages',
  creatorAllSources: 'All Platforms',
  creatorSponsors: 'Support Platforms',
  creatorWorksCountTpl: 'Author Works ({count})',
  creatorEmptyAuthors: 'No creators found',
  creatorEmptyWorks: 'No creator works found',
  trackedChapterCountTpl: 'JM{id} · {count} ch. recorded',
  editBookmarkNoteTitle: 'Edit Bookmark Note',
  bookmarkNotePlaceholder: 'Enter note (leave blank to clear)',
  emptyBookmarksHint: 'No bookmarks yet. Tap the bookmark icon in the reader to add one.',
  bookmarkPageTpl: '{chapter}Page {page}',
  notePrefixTpl: 'Note: {note}',
  filePickerError: 'Unable to open file picker',
  preparingImportTpl: 'Preparing {count} file(s)...',
  importingLocalComics: 'Importing Local Comics',
  unsupportedArchiveErrTpl: '{name}: Only .zip / .cbz are supported (.rar / .7z / .pdf unsupported)',
  cannotGetLocalPathErr: '{name}: Cannot access local file path',
  importSummarySuccessTpl: 'Imported {count} title(s) ({chapters} ch. · {pages}P)',
  importSummaryFailedTpl: 'Skipped ({count}):',
  importDone: 'Import Complete',
  importFailed: 'Import Failed',
  importPartial: 'Partially Imported',
  exportTitleTpl: 'Export "{title}"',
  exportDesc: 'Fast uncompressed packaging (ZIP_STORED) preserving page order & metadata',
  shareCbz: 'Share .cbz (Comic Archive, Recommended)',
  shareZip: 'Share .zip (Standard Archive)',
  saveCbz: 'Save to Device (.cbz)',
  saveZip: 'Save to Device (.zip)',
  packingArchive: 'Packing Comic Archive',
  saveArchiveDialogTitle: 'Save Comic Archive',
  exportSuccess: 'Export Successful',
  exportSavedTpl: 'Saved as {file}',
  exportFailed: 'Export Failed',
  offlineChaptersPagesTpl: '{chapters} ch. · {pages}P',
  folderLabelTpl: 'Folder: {name}',
  moveFolder: 'Move Folder',
  exportArchive: 'Export',
  onlineDetail: 'Online Info',
  continueOfflinePageTpl: 'Resume Offline (p.{page})',
  startOfflineReading: 'Read Offline',
  dlTasksCountTpl: 'Download Tasks ({count})',
  cachedChaptersCountTpl: 'Cached Chapters ({count})',
  chaptersDownloadingHint: 'Chapters are downloading and will be ready shortly',
  chapterPagesTapHintTpl: '{pages}P · Tap to read offline',
  deleteWholeOfflineTitle: 'Delete Offline Cache',
  deleteWholeOfflineMsgTpl: 'Delete all locally cached images for "{title}"?',
  deleteWholeOfflineBtn: 'Delete All Offline Cache',
  downloadedBadgeQueueTpl: 'Downloaded ({count} · {active} active)',
  downloadedBadgeTpl: 'Downloaded ({count})',
  shelfItemsTab: 'Shelf Items',
  shelfItemsDesc: 'Saves comic IDs, titles & covers only without using storage',
  shelfDownloadedDesc: 'Locally downloaded comics with folders, live progress & offline reading',
  noShelvesRightTopHint: 'No shelves yet, tap "+ New" above',
  emptyShelfHint: 'This shelf is empty. Add titles from a comic detail page.',
  downloadedChip: 'Offline',
  allCountTpl: 'All ({count})',
  uncategorizedCountTpl: 'Uncategorized ({count})',
  orderRecentCached: 'Recently Cached',
  orderByTitle: 'Title',
  importZipCbz: 'Import .zip/.cbz',
  dlQueueHeaderTpl: 'Download Queue ({count})',
  clearFinished: 'Clear Finished',
  emptyDownloadedAllHint: 'No downloaded comics yet. Tap Download on a comic or Import .zip/.cbz.',
  emptyDownloadedFolderHint: 'No downloaded comics in this folder',
  lanLibEmpty: 'No downloaded comics on server',
  scanServerDir: 'Scan Server',
  lanSearchHint: 'Filter server library by title, author, or tag...',
  formatAll: 'All Formats',
  formatFolder: 'Folder',
  formatZip: 'ZIP/CBZ',
  sortLatestScan: 'Latest Scan',
  sortBySize: 'By Size',
  sortByPages: 'By Pages',
  sortByTitle: 'By Title',
  lanLibNoMatch: 'No matching server comics found',
  serverDlQueueEmpty: 'Server download queue is empty',
  serverDlMetaTpl: '{status} · {progress}% · {done}/{total}P',
  taskStatusRunningTpl: 'Downloading · {pct}% ({done}/{total}P)',
  taskFetchingChapter: 'Fetching chapter pages...',
  taskQueuedWaiting: 'Waiting in queue...',
  taskPausedTpl: 'Paused · {done}/{total}P',
  taskFailedTpl: 'Failed: {err}',
  taskCompleted: 'Completed',
  taskCancelled: 'Cancelled',
  pause: 'Pause',
  resumeAction: 'Resume',
  badgePreparing: 'Preparing',
  badgeDownloadingTpl: 'DL {pct}%',
  badgeFailed: 'Failed',
  badgePaused: 'Paused',
  badgeChaptersPagesTpl: '{chapters}ch · {pages}P',
  readerNoImagesErr: 'No chapter images found. Check your network or switch routes.',
  readerAutoPaused: 'Auto-read paused',
  readerAutoScrollOn: 'Auto-scroll enabled',
  readerAutoFlipOn: 'Auto-flip enabled',
  readerModeVerticalBanner: 'Webtoon · Continuous vertical scroll',
  readerModeLtrBanner: 'L→R · Click right, swipe, or use arrow keys for next page',
  readerModeRtlBanner: 'Manga · Click left, swipe, or use arrow keys for next page',
  readerModeDoubleBanner: 'Double Page · Great for wide screens, tablets & landscape',
  readerFirstPageWithPrev: 'Page 1 · Switch to previous chapter',
  readerFirstPage: 'Already on page 1',
  readerLastPageWithNext: 'Last page · Tap "Next Ch." to continue',
  readerLastPage: 'Already on last page',
  readerThumbsTitleTpl: 'Quick Jump ({count} pages)',
  readerChaptersTitleTpl: 'Chapters ({count})',
  readerCurrent: 'Current',
  readerBookmarksTitleTpl: 'Bookmarks ({count})',
  readerBookmarkNoteHintTpl: 'Note for page {page} (optional)...',
  readerBookmarkUpdated: 'Bookmark note updated',
  readerBookmarkSavedTpl: 'Saved bookmark for page {page}',
  readerUpdate: 'Update',
  readerEmptyBookmarks: 'No bookmarks yet. Save the current page above.',
  readerSettingsTitle: 'Reader Settings',
  readerBackdrop: 'Canvas Backdrop',
  readerBgObsidian: 'Deep Sea',
  readerBgBlack: 'Black',
  readerBgPaper: 'Paper',
  readerDoubleRtl: 'Double Page RTL (Manga)',
  readerDoubleCoverOffset: 'Separate Cover Page',
  readerPageGapTpl: 'Webtoon Page Gap ({gap}px)',
  readerAutoSpeedTpl: 'Auto-read Speed ({speed})',
  readerAutoSpeedSub: 'Vertical scroll / timed page turn speed',
  readerViewBookmarks: 'View Bookmarks & Notes',
  readerBookmarksCountUnitTpl: '{count}',
  readerPreloadCount: 'Preload Pages',
  readerPreloadSub: 'Decrypt upcoming pages in background',
  readerDragLockTitle: 'Drag Region Lock',
  readerDragLockSub: 'Keep zoomed images inside bounds and lock pan axis while dragging',
  readerSideInsetPortraitTpl: 'Portrait / Narrow Side Inset ({pct}%)',
  readerSideInsetLandscapeTpl: 'Landscape / Wide Side Inset ({pct}%)',
  commentBlockedBannerTpl: 'Comment hidden (matched: {keyword})',
  commentBlockedReveal: 'Reveal',
  commentReplyBlockedTpl: '1 reply hidden (matched: {keyword}), tap to view',
  commentBlockActionTitle: 'Block Comment',
  commentBlockReplyActionTitle: 'Block Reply',
  commentBlockActionMessage: 'This comment and identical or similar spam will be collapsed automatically.',
  commentBlockContentOption: 'Block content & duplicate spam',
  commentBlockExtractOption: 'Edit keyword to block…',
  commentBlockUserOptionTpl: 'Block user ({user})',
  commentBlockExtractTitle: 'Edit Filter Keyword',
  commentBlockExtractHint: 'Keep the spam phrase, URL, or handle to block similar spam',
  commentBlockAddConfirm: 'Add Block',
  commentBlockedRehide: 'Collapse',
  commentBlockedUnblock: 'Unblock',
  commentBlockedRevealedTpl: 'Temporarily shown · Matched: {keyword}',
  commentBlockAddedHint: 'Blocked content and matching spam',
  sectionCommentBlock: 'Comment Keyword Filter',
  commentBlockPlaceholder: 'Add spoiler, spam, or unwanted keywords...',
  commentBlockEmptyTitle: 'No comment filter keywords',
  commentBlockEmptySub: 'Matching comments and replies are collapsed; you can also block spam directly in comment sections',
  commentBlockClearConfirmTitle: 'Clear Comment Keywords',
  commentBlockClearConfirmMsgTpl: 'Remove all {count} comment filter keywords?',
  sectionAppLock: 'Privacy & App Lock',
  appLockTitle: 'Biometric App Lock',
  appLockSub: 'Require biometrics or device passcode on launch and after background timeout',
  appLockTimeoutLabel: 'Auto-Lock Delay',
  appLockTimeoutImmediate: 'Now',
  appLockTimeout30s: '30s',
  appLockTimeout1m: '1 min',
  appLockTimeout5m: '5 min',
  appLockUnavailableMsg: 'No biometrics or device screen lock is configured on this device',
  appLockPromptReason: 'Authenticate to unlock JMlis',
  appLockVerifyEnableReason: 'Authenticate to enable biometric App Lock',
  appLockVerifyDisableReason: 'Authenticate to disable biometric App Lock',
  appLockScreenTitle: 'JMlis is Locked',
  appLockScreenSubtitle: 'Verify with biometrics or your device passcode to continue',
  appLockUnlockBtn: 'Unlock',
  readerLoadFailed: 'Failed to load chapter images',
  readerNextChapterBarTpl: 'Next Chapter: {chapter}',
  readerNextChapterRtlTpl: '← Next: Ch. {index}',
  readerNextChapterLtrTpl: 'Next: Ch. {index} →',
  readerBookmarkToggleRemoved: 'Removed bookmark (long press for note)',
  readerBookmarkToggleSavedTpl: 'Bookmarked page {page} (long press for note)',
  readerPrevChapterBtn: '‹ Prev Ch.',
  readerTocBtnTpl: 'Chapters ({count})',
  readerNextChapterBtn: 'Next Ch. ›',
  readerModeVertical: 'Webtoon',
  readerModeLtr: 'L→R',
  readerModeRtl: 'Manga',
  readerModeDouble: 'Double',
  readerImageRetry: 'Failed to load, tap to retry',
  settingsTitle: 'Me & Settings',
  checkinAlreadyTitle: 'Already Checked In',
  checkinSuccessTitle: 'Checked In!',
  checkinFailedTitle: 'Check-in Failed',
  pinRequiredTitle: 'PIN Required',
  enterPinUnlock: 'Enter PIN',
  pairingSuccessTitle: 'Paired',
  connSuccessTitle: 'Connected',
  configImportedTitle: 'Config Imported',
  probeResultTitle: 'Probe Result',
  currentEffectiveAddrTpl: '{msg}\nActive URL: {url}',
  enterLanPinTitle: 'Enter LAN PIN',
  lanPinPromptTpl: 'Server ({url}) requires a PIN to unlock access token.',
  enterPinPlaceholder: 'Enter PIN',
  unlockAndConnect: 'Unlock & Connect',
  unlockFailedTitle: 'Unlock Failed',
  pairingConnFailedTitle: 'Pairing Failed',
  pairingConnFailedMsgTpl: 'Could not reach ({urls}). Kept current URL:\n{prev}\n\nVerify both devices are on the same LAN and firewall allows the port.',
  replaceWithImported: 'Use Imported URL Anyway',
  keepOriginalAddr: 'Keep Current URL',
  importPairingTitle: 'Import LAN Pairing URI',
  importPairingPlaceholder: 'Paste jmlis://connect?... or http://IP:8800',
  importAndConnect: 'Import & Connect',
  invalidFormatTitle: 'Invalid Format',
  invalidPairingMsg: 'Paste a jmlis://connect?... pairing URI or a valid http URL.',
  alreadyLatestTitle: 'Up to Date',
  alreadyLatestMsgTpl: 'Current v{cur} is the latest version (remote: {tag}).',
  checkUpdateFailedTitle: 'Update Check Failed',
  cannotOpenBrowserTitle: 'Cannot Open Browser',
  manualVisitRepoTpl: 'Please visit the repository manually:\n{url}',
  statusProbing: 'Probing...',
  statusLanCompactMsTpl: 'LAN {ms}ms',
  statusLanCompact: 'LAN',
  statusLanFullMsTpl: 'LAN Connected · {ms}ms',
  statusLanFull: 'LAN Connected',
  statusNeedPin: 'PIN Locked',
  statusLanUnreachable: 'LAN Offline',
  statusDirectCompact: 'Direct',
  statusDirectFull: 'Direct Mode',
  coinLabelTpl: 'Coins {coin} · {channel}',
  channelLanSync: 'LAN Sync',
  channelDirectSession: 'Direct Session',
  checkingIn: 'Checking in...',
  dailyCheckin: 'Check In',
  dailyCalendar: 'Calendar',
  logout: 'Sign Out',
  notLoggedInTitle: 'Not Signed In',
  notLoggedInDesc: 'Supports both Direct and LAN login',
  sectionHybridMode: 'CONNECTION MODE',
  prefAuto: 'Auto',
  prefLanOnly: 'LAN Only',
  prefDirectOnly: 'Direct Only',
  lanConnectedDesc: 'Connected to LAN server (syncs progress, comments & server cache)',
  lanPinDesc: 'LAN server is PIN-protected; pair or verify PIN Token to unlock',
  lanUnreachableDesc: 'Forced LAN mode, but server is unreachable',
  directPinDesc: 'LAN server detected with PIN lock; unlock to switch to LAN mode',
  directDesc: 'Direct connection to JM (supports login, favorites & check-in)',
  sectionLanAddress: 'LAN SERVER ADDRESS',
  connectedLatencyTpl: '● Connected ({ms}ms)',
  connectedNoLatency: '● Connected',
  addressLabel: 'URL',
  tokenLabel: 'Token',
  tokenPlaceholder: 'Optional (if PIN is enabled)',
  probingConnection: 'Testing connection...',
  saveAndProbe: 'Save & Test Connection',
  scanPairingQr: 'Scan LAN Pairing QR',
  scanPairingQrSub: 'Scan pairing QR code from PC or server Settings to connect',
  pastePairingUri: 'Paste Pairing URI',
  pastePairingUriSub: 'Import jmlis:// URI copied from PC or server Settings',
  desktopLanPairingTitle: 'Phone QR Pairing (LAN Sync)',
  desktopLanPairingConnectedHint: 'Open JMlis on your phone (Settings → LAN → Scan QR) and scan the code below to sync reading progress and browse this library.',
  desktopLanPairingOfflineHint: 'No LAN server connected yet. To share your library and sync with your phone, start the local server via start-panel.bat in the project root (or enter your NAS server URL). Once connected, the pairing QR code will appear here automatically.',
  desktopProbeLocalhostBtn: 'Probe Local 127.0.0.1:8800',
  desktopCopyPairingUri: 'Copy Pairing URI',
  desktopPairingCopied: 'Pairing URI Copied',
  desktopRefreshQr: 'Refresh QR',
  desktopLanAddressesLabel: 'LAN Addresses',
  statusHostSharingCompact: 'Sharing LAN',
  statusDesktopSyncCompact: 'PC Sync',
  statusDesktopSyncCompactMsTpl: 'PC · {ms}ms',
  statusDesktopSyncFull: 'PC Sync Connected',
  statusDesktopSyncFullMsTpl: 'PC Sync · {ms}ms',
  desktopSyncConnectedDesc: 'Connected to PC client (two-way sync for history, bookmarks, shelves & tracked + shared PC offline library; online browsing stays direct)',
  desktopLanHostSectionTitle: 'Built-in LAN Sharing (Phone QR Pairing)',
  desktopLanHostToggleTitle: 'Enable Built-in LAN Server',
  desktopLanHostRunningSubTpl: 'Listening on port {port} · No Python / start-panel.bat required',
  desktopLanHostStoppedSub: 'Turn on to generate a QR code for phone sync and shared offline library',
  desktopLanHostRunningHint: 'Open JMlis on your phone (Settings → LAN → Scan QR) and scan the code below to pair directly with this PC (syncs history, bookmarks, shelves, tracked & tags, plus shares offline downloads).',
  desktopLanHostStoppedHint: 'Enable the switch above to start the lightweight built-in LAN server and display the pairing QR code immediately—no Python or start-panel.bat needed.',
  desktopLanHostFirewallTip: 'If your phone cannot connect, verify both devices share the same Wi-Fi and allow JMlis through Windows Firewall on private networks.',
  desktopLanHostPortLabel: 'Port',
  desktopLanHostPinLabel: 'Access PIN',
  desktopLanHostPinPlaceholder: 'Leave empty for no PIN (optional)',
  desktopLanHostApplyBtn: 'Apply Port / PIN',
  desktopLanHostSharedCountTpl: 'Sharing {count} offline album(s)',
  desktopLanHostLastSyncTpl: 'Last sync: {time} ({ip})',
  desktopExternalLanSectionTitle: 'Connect to External LAN Server (NAS / Standalone)',
  desktopLanHostPortInvalidMsg: 'Please enter a valid port between 1024 and 65535',
  desktopStorageSectionTitle: 'Downloads & Storage',
  offlineDirTitle: 'Offline Manga Directory',
  offlineDirBadgeDefault: 'Default',
  offlineDirBadgeCustom: 'Custom',
  offlineDirDefaultFallback: 'Documents / offline',
  offlineDirStatsTpl: '{albums} cached comics · ~{size}',
  offlineDirEmptySub: 'No offline comics here yet · Pick any drive or folder',
  offlineDirChangeBtn: 'Change Folder',
  offlineDirOpenBtn: 'Open Folder',
  offlineDirResetBtn: 'Reset Default',
  offlineDirPickerTitle: 'Choose Offline Manga Folder',
  offlineDirConfirmTitle: 'Change Download Folder',
  offlineDirResetConfirmTitle: 'Reset to Default Folder',
  offlineDirConfirmMsgTpl: 'Offline comics exist in:\n{old}\n\nTarget folder:\n{next}\n\nMove existing comics to the new folder?',
  offlineDirMigrateAndSwitch: 'Migrate Comics & Switch',
  offlineDirSwitchOnly: 'Switch Folder Only',
  offlineDirMigratingTitle: 'Migrating Offline Comics...',
  offlineDirMigratingSub: 'Cross-drive copy may take a moment. Please keep JMlis open.',
  offlineDirMigratedDoneTpl: 'Migrated {files} files to: {path}',
  offlineDirMigratedCleanupWarnTpl: 'Migrated {files} files, but {count} old files could not be removed (in use)',
  offlineDirSwitchedDoneTpl: 'Download folder switched to: {path}',
  offlineDirSameNotice: 'Selected folder is already active',
  offlineDirActiveDownloadsErr: 'Pause or finish active downloads before changing the folder',
  offlineDirNestedPathErr: 'Target folder cannot be inside or contain the current folder',
  offlineDirInvalidTargetErr: 'Selected folder is not writable or inaccessible',
  offlineDirOpenFailed: 'Unable to open folder',
  customHiddenCoverTitle: 'Hidden Cover Appearance',
  customHiddenCoverDefaultSub: 'Using default minimalist cover',
  customHiddenCoverCustomSub: 'Using custom hidden cover',
  customHiddenCoverPickBtn: 'Choose Image',
  customHiddenCoverResetBtn: 'Reset Default',
  customHiddenCoverPickerTitle: 'Choose Custom Hidden Cover',
  customHiddenCoverSaved: 'Custom hidden cover updated',
  customHiddenCoverCleared: 'Restored default hidden cover',
  customHiddenCoverInvalidErr: 'Selected image is invalid or exceeds 20 MB',
  sectionAppProxy: 'APP PROXY (DIRECT MODE)',
  enableAppProxy: 'Enable App Proxy',
  proxyOnSubTpl: 'Active: {scheme}://{host}:{port} (LAN bypasses proxy)',
  proxyReadyOffSub: 'Off (direct connection; saved proxy config retained)',
  proxyIncompleteSub: 'Enter a valid proxy host and port first',
  incompleteConfigTitle: 'Incomplete Configuration',
  incompleteProxyMsg: 'Enter a valid proxy URL and port (e.g. http://127.0.0.1:7890 or socks5://127.0.0.1:7891) first.',
  proxyAddressLabel: 'Proxy URL',
  usernameLabel: 'User',
  optionalNoAuth: 'Optional',
  passwordLabel: 'Pass',
  optionalAutoEscape: 'Optional (auto-escaped)',
  testingProxy: 'Testing proxy connectivity...',
  testProxyConn: 'Test Proxy Connectivity',
  cannotTestTitle: 'Cannot Test',
  cannotTestProxyMsg: 'Enter a valid proxy URL and port first.',
  testPassTitle: 'Test Passed',
  testFailTitle: 'Connection Failed',
  saveProxyConfig: 'Save Proxy Config',
  invalidProxyTitle: 'Invalid Proxy URL',
  invalidProxyMsg: 'Use http://host:port or socks5://host:port (port 1-65535), or http://user:pass@host:port.',
  proxySavedTitle: 'Proxy Config Saved',
  proxySavedOnMsgTpl: 'Proxy enabled: {scheme}://{host}:{port}',
  proxySavedOffMsg: 'Saved; proxy switch is currently off (direct connection).',
  proxyFooterNote: 'Supports HTTP (Basic/Digest auth) and SOCKS5, or http://user:pass@host:port. LAN server and private IPs always connect directly.',
  sectionDirectDomains: 'DIRECT MODE DOMAIN SPEED TEST',
  directApiDomainsLabel: 'Direct API Hosts',
  directImageDomainsLabel: 'Direct Image CDNs',
  probeDirectDomainsBtn: 'Speed Test Direct Hosts',
  probingDirectDomainsBtn: 'Probing hosts...',
  resetDirectDomainsBtn: 'Restore Default Auto Order',
  pinFastestNodes: 'Pin Fastest',
  pinNode: 'Pin',
  primaryNodeBadge: 'Primary',
  nodeUnreachable: 'Unreachable',
  directDomainsNote: 'Applies to Direct mode and persists locally; automatic fallback to backup hosts remains active if primary fails.',
  refreshOfficialDomainsBtn: 'Refresh Official Hosts & Probe',
  addCustomDomainBtn: 'Add Custom Host',
  customDomainInputTitle: 'Add Custom Domain',
  customDomainInputHint: 'e.g. www.cdnhth.net',
  customDomainTag: 'Custom',
  customDomainAdded: 'Custom domain added to rotation',
  customDomainRemoved: 'Custom domain removed',
  customDomainInvalid: 'Please enter a valid hostname (e.g. www.cdnhth.net)',
  mediaCacheSectionTitle: 'MEDIA CACHE & SNAPSHOTS',
  mediaCacheStatsTpl: 'Covers {covers} · Pages {pages} · Total {mb} MB',
  mediaCacheEmpty: 'No cached media yet',
  clearMediaCacheBtn: 'Clear Cache & Snapshots',
  clearMediaCacheDone: 'Media cache & snapshots cleared (offline downloads preserved)',
  sectionBlockedTags: 'BLACKLIST',
  blockedTagsPlaceholder: 'Keyword, e.g. #NTR...',
  blockedPlaceholderTag: 'Tag name, e.g. NTR...',
  blockedPlaceholderAuthor: 'Author name...',
  blockedPlaceholderTitle: 'Title keyword...',
  blockedTagsEmpty: 'No blocked keywords (syncs automatically with LAN server)',
  blockedScopeAll: 'All',
  blockedScopeTag: 'Tag',
  blockedScopeAuthor: 'Author',
  blockedScopeTitle: 'Title',
  blockedScopeTagShort: 'Tag',
  blockedScopeAuthorShort: 'Author',
  blockedScopeTitleShort: 'Title',
  blockedExact: 'Exact',
  blockedMatchExactLabel: 'Exact match',
  blockedMatchContainsLabel: 'Contains',
  blockedComposerHint: 'New rule',
  blockedRuleCountTpl: '{count} rules',
  blockedEditRuleTitleTpl: 'Edit Rule "{term}"',
  blockedEditRuleDesc: 'Each rule can target a different scope and match mode',
  blockedDeleteRule: 'Remove rule',
  blockedClearConfirmTitle: 'Clear Blacklist',
  blockedClearConfirmMsgTpl: 'Remove all {count} blacklist rules?',
  blockedEmptyTitle: 'No blacklist rules yet',
  blockedEmptySub: 'Add independent rules for tags, authors, or titles. Syncs over LAN.',
  blockedClearAll: 'Clear all',
  blockedEnrichLabel: 'Auto-enrich list tags',
  blockedEnrichDesc: 'Quietly enriches missing list tags with persistent cache and rate-limit protection',
  blockedSyntaxHint: 'Strips leading #, matches Simplified/Traditional both ways, and supports tag:/author:/title:/=exact. Short ASCII words use word boundaries. Favorites and shelves are never hidden.',
  tagsBlockOption: 'Block this tag',
  tagsBlockOptionDesc: 'Hide comics with this tag in Home, Explore, and Search',
  tagsBlockAddedTpl: 'Blocked: {rule}',
  tagsBlockRemovedTpl: 'Unblocked: {rule}',
  albumBlockedBannerTitleTpl: 'Matched block rule "{rule}"',
  albumBlockedBannerDesc: 'Reading and download controls are collapsed. Tap below to reveal anyway.',
  albumBlockedReveal: 'Show anyway',
  albumQuickBlock: 'Block Tag/Author',
  albumQuickBlockTitle: 'Quick-block tag or author',
  albumQuickBlockAuthors: 'Authors',
  albumQuickBlockTags: 'Tags',
  sectionLocalFavoriteTags: 'LOCAL FAVORITE TAGS',
  localFavoriteTagsPlaceholder: 'Favorite tag, e.g. Full Color...',
  localFavoriteTagsEmpty: 'No local favorite tags yet (available offline & synced with LAN)',
  localFavCountTpl: '{count} tags',
  localFavEmptyTitle: 'No local favorite tags',
  localFavEmptySub: 'Save quick filter tags offline; syncs automatically over LAN.',
  tagsPanelTitle: 'Favorite Tags',
  tagsCloudSection: 'Cloud Favorite Tags',
  tagsLocalSection: 'Local Favorite Tags',
  tagsCloudBadgeTpl: 'Cloud {count}',
  tagsLocalBadgeTpl: 'Local {count}',
  tagsManage: 'Manage',
  tagsRefresh: 'Refresh Cloud',
  tagsLoginHint: 'Sign in to JM account to sync Cloud Favorite Tags',
  tagsGoLogin: 'Sign In',
  tagsCloudEmpty: 'No cloud favorite tags yet',
  tagsLocalEmpty: 'No local favorite tags yet. Tap Manage to add one.',
  tagsAddPlaceholder: 'Add local favorite tag...',
  tagsCopyToLocal: 'Save to Local',
  tagsCopyToCloud: 'Sync to Cloud',
  tagsCollectTag: 'Favorite Tag',
  tagsCollectedTag: 'Favorited Tag',
  tagsSheetTitleTpl: 'Favorite Tag #{tag}',
  tagsCloudOption: 'Cloud Favorite (JM Account)',
  tagsCloudOptionDesc: 'Synced to official JM account with update timestamps',
  tagsLocalOption: 'Local Favorite (Cross-Device)',
  tagsLocalOptionDesc: 'Available offline/logged out and synced over LAN',
  tagsSearchThisTag: 'Search comics with this tag',
  tagsToastCloudAdded: 'Added to cloud favorite tags',
  tagsToastCloudRemoved: 'Removed from cloud favorite tags',
  tagsToastLocalAdded: 'Added to local favorite tags',
  tagsToastLocalRemoved: 'Removed from local favorite tags',
  sectionAppearanceAndAbout: 'LANGUAGE, APPEARANCE & ABOUT',
  settingsTabAccount: 'Account',
  settingsTabBlacklist: 'Blacklist & Tags',
  settingsTabAppearance: 'Display',
  settingsTabLan: 'LAN',
  settingsTabProxy: 'Proxy',
  sectionUpdatesAndAbout: 'UPDATES & ABOUT',
  sectionInterfaceSettings: 'INTERFACE & PRIVACY',
  sectionReaderDefaults: 'READER DEFAULTS',
  languageTitle: 'Language',
  langZhHans: '简中',
  langZhHant: '繁中',
  langEn: 'English',
  remoteConvTitle: 'Traditional → Simplified',
  remoteConvSub: 'Convert Traditional Chinese titles, tags & comments from JM into Simplified',
  remoteConvAuto: 'Auto',
  remoteConvAlways: 'Always',
  remoteConvOff: 'Original',
  themeTitle: 'Theme',
  themeSystem: 'System',
  themeLight: 'Light',
  themeDark: 'Dark',
  coverPrivacyTitle: 'Cover Privacy',
  coverPrivacySub: 'Tap blurred covers to peek temporarily',
  coverShow: 'Show',
  coverBlur: 'Blur',
  coverHide: 'Hide',
  gridColumnsTitle: 'Grid Columns',
  gridColumnsSub: 'Applies to comic grids; hides rank and ID chips at 3+ cols while keeping category tags',
  gridColumnsAuto: 'Auto',
  gridColumns2: '2 Cols',
  gridColumns3: '3 Cols',
  gridColumns4: '4 Cols',
  defaultReaderModeTitle: 'Default Reader Mode',
  readerPreloadTitle: 'Reader Preload Pages',
  readerPreloadSettingsSub: 'Decrypt upcoming pages in advance',
  autoCheckUpdatesTitle: 'Auto-Check Updates on Launch',
  autoCheckUpdatesSub: 'Check GitHub Releases automatically',
  checkAppUpdateTitle: 'Check for App Updates',
  checkingUpdatesSub: 'Checking GitHub Releases...',
  newVersionFoundSubTpl: 'New version {tag} available, tap to install',
  checkUpdateIdleSub: 'Check and download latest release from GitHub Releases',
  newVersionBadge: 'NEW',
  aboutSubtitleTpl: 'v{ver} · Give it a Star on GitHub if you like it!',
  starBtn: 'Star',
  dailyCalendarFallback: 'Daily Check-in Calendar',
  dailyStreakTpl: '{days} days checked in this month',
  dailyProgressTpl: 'Progress {progress}',
  daily3DaysTpl: '3 days: +{coin} Coins / +{exp} EXP',
  daily7DaysTpl: '7 days: +{coin} Coins / +{exp} EXP',
  dailyBonusChar: '★',
  dailyCheckedToday: 'Checked in Today',
  dailyCheckinNow: 'Check In Now',
  qrTitle: 'Scan QR Code',
  qrHint: 'Point camera at the pairing QR code in PC or server "Settings → LAN"',
  qrInvalid: 'Not a valid JMlis pairing QR code',
  qrImageNotFound: 'No valid JMlis pairing QR code found in the selected image',
  qrImageParseFailed: 'Failed to decode image QR code; try camera scan or paste URI',
  qrNoPermissionTitle: 'Camera Permission Denied',
  qrUnsupportedTitle: 'Camera Scan Unavailable',
  qrFailedTitle: 'Camera Error',
  qrNoPermissionMsg: 'Allow camera access in system settings, or pick a QR image from your gallery below.',
  qrUnsupportedMsg: 'Pick a QR image from your gallery below, or paste the pairing URI in Settings.',
  qrAnalyzing: 'Scanning image...',
  qrPickFromAlbum: 'Scan QR from Gallery',
  updateCachedReady: 'Cached update package ready to install',
  updatePartialKeptTpl: '{bytes} downloaded, ready to resume',
  updateResuming: 'Resuming download...',
  updateDownloadingFromGh: 'Downloading update package from GitHub Releases...',
  updateContinueDownload: 'Continuing download...',
  updateRetryWaitTpl: 'Network hiccup, retrying ({attempt}/{max}) in {sec}s...',
  updateDownloadedOpening: 'Download complete, launching installer...',
  updateFailedKeptTpl: 'Kept {bytes} progress; tap below to resume',
  updateCopiedLink: 'Cannot open browser; download link copied to clipboard',
  updateFoundTitleTpl: 'New Version {tag}',
  updateVersionMetaTpl: 'Current v{cur} → Latest {tag}',
  updatePublishedAtTpl: 'Published {date}',
  updateEmptyBody: 'No release notes provided. Updating is recommended.',
  updateProgressPctTpl: 'Downloading update {pct}%',
  updateProgress: 'Downloading update...',
  updateKeptPctTpl: 'Saved progress {pct}%',
  updateKeptProgress: 'Partial download saved',
  updateCancelDownload: 'Cancel Download',
  updateOpeningInstaller: 'Opening installer...',
  updateInstallNow: 'Install Update',
  updateResumePctTpl: 'Resume ({pct}%)',
  updateResume: 'Resume Download',
  updateDownloadAndInstall: 'Download & Install',
  updateGoGithub: 'Download on GitHub',
  updateOpenInBrowser: 'Open in Browser',
  updateIgnoreVersion: 'Ignore This Version',
  desktopSectionTitle: 'Desktop Window & Hotkeys',
  desktopHotkeyTitle: 'Global Wake / Boss Key',
  desktopHotkeySub: 'Show & focus from background, or hide to tray when focused',
  desktopHotkeyDialogTitle: 'Set Global Wake Hotkey',
  desktopHotkeyDialogHint: 'Press a key combination including Ctrl / Alt / Shift',
  desktopHotkeyNeedMod: 'Include at least one modifier: Ctrl, Alt, Shift, or Win',
  desktopHotkeyResetDefault: 'Reset Default',
  desktopHotkeySaveFailed: 'Hotkey may already be in use by another app',
  desktopMinimizeToTrayTitle: 'Minimize to tray on close',
  desktopMinimizeToTraySub: 'Keep running in the background for instant hotkey wake',
  desktopAlwaysOnTopTitle: 'Always on top',
  desktopAlwaysOnTopSub: 'Keep JMlis above other desktop windows',
  desktopResetWindowTitle: 'Reset window size & position',
  desktopResetWindowSub: 'Restore default 1180×780 centered window',
  desktopResetWindowDone: 'Window bounds reset to default',
  desktopOpenFolder: 'Open Folder',
  desktopDownloadUpdate: 'Download Update',
  desktopQuickSearchTip: 'Quick Search (Ctrl+K)',
  desktopPrivacyTip: 'Toggle Cover Privacy',
  desktopPinTip: 'Always on Top',
  desktopMinimizeTip: 'Minimize',
  desktopMaximizeTip: 'Maximize',
  desktopRestoreTip: 'Restore',
  desktopCloseTip: 'Close',
  desktopTrayShowHide: 'Show / Hide JMlis',
  desktopTrayQuit: 'Quit JMlis',
  gridColumns5: '5 Cols',
  gridColumns6: '6 Cols',
);
