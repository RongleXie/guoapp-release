"""Recognize opt-in PiP instrumentation from the compiled HAP payload."""
import zipfile

APP_LIBRARY = 'libs/arm64-v8a/libapp.so'
PIP_MARKER = b'GUOAPP_OHOS_PIP_RESTORE_DIAGNOSTICS_V1'


def hap_pip_diagnostics(hap):
    try:
        with zipfile.ZipFile(hap) as archive:
            entries = [entry for entry in archive.infolist() if entry.filename == APP_LIBRARY]
            if len(entries) != 1 or entries[0].is_dir():
                raise SystemExit('Cannot identify the unique HarmonyOS application library')
            return PIP_MARKER in archive.read(entries[0])
    except (OSError, ValueError, KeyError, RuntimeError, zipfile.BadZipFile) as error:
        raise SystemExit('Cannot inspect HarmonyOS diagnostic instrumentation') from error


def declared_pip_diagnostics(report):
    if 'diagnostics' in report:
        declared = report['diagnostics']
        if (not isinstance(declared, dict) or set(declared) != {'ohosPipRestoreMarker'}
                or type(declared['ohosPipRestoreMarker']) is not bool):
            raise SystemExit('Invalid HarmonyOS diagnostic inventory')
        return declared['ohosPipRestoreMarker']
    return None


def verify_release_diagnostics(report, hap):
    active = hap_pip_diagnostics(hap)
    declared = declared_pip_diagnostics(report)
    if declared is not None and declared != active:
        raise SystemExit('HarmonyOS diagnostic inventory differs from the application library')
    if active:
        raise SystemExit('HarmonyOS PiP diagnostic packages cannot be formally released')
