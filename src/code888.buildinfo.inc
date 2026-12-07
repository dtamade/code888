{ Fallback build identity. The build system regenerates a filled copy into
  build/generated/code888.buildinfo.inc and adds that directory with -Fi.
  This file keeps direct `fpc` builds (without make) working. }
const
  CODE888_BUILD_COMMIT = 'unknown';
  CODE888_BUILD_COMMIT_SHORT = 'unknown';
  CODE888_BUILD_CORE_REV = 'unknown';
  CODE888_BUILD_CORE_SHORT = 'unknown';
  CODE888_BUILD_FPC = 'unknown';
  CODE888_BUILD_DATE = 'unknown';
  CODE888_BUILD_CHANNEL = 'dev';
  CODE888_BUILD_DIRTY = True;
