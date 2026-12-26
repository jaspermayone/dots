#!/usr/bin/env python3
"""Remove Claude Code project folders that hold nothing, and old backups.

A project folder in ~/.claude/projects is removed when it holds no file with
content anywhere in it (only empty files and empty folders), and did not change
in the last day. A folder that cannot be read in full is kept. Background
tasks make one folder each, and cleanupPeriodDays removes old sessions but
leaves their folders, so these folders pile up.

A backup that this cleanup work made (~/.claude/backups/projects-audit-*.tar.gz)
is removed when it is older than 30 days. Other backups are never touched.

Run with --dry-run to list what would go.
"""

import os
import shutil
import sys
import time

HOME = os.path.expanduser("~")
PROJECTS = os.path.join(HOME, ".claude", "projects")
BACKUPS = os.path.join(HOME, ".claude", "backups")
MIN_AGE = 1 * 86400
BACKUP_AGE = 30 * 86400
DRY = "--dry-run" in sys.argv


def newest_mtime(path):
    newest = os.lstat(path).st_mtime
    for dirpath, dirnames, filenames in os.walk(path):
        for name in dirnames + filenames:
            try:
                newest = max(newest, os.lstat(os.path.join(dirpath, name)).st_mtime)
            except OSError:
                pass
    return newest


def has_content(path):
    # Any file that is not an empty regular file counts: a session, a memory
    # file, a subagent or tool-result folder, or a layout this script does not
    # know yet. Sessions in subfolders count too.
    def unreadable(error):
        raise error

    try:
        for dirpath, _, filenames in os.walk(path, onerror=unreadable):
            for name in filenames:
                st = os.lstat(os.path.join(dirpath, name))
                if not os.path.isfile(os.path.join(dirpath, name)) or st.st_size > 0:
                    return True
    except OSError:
        return True
    return False


def remove(path):
    if DRY:
        print("would remove " + path)
        return True
    try:
        if os.path.isdir(path):
            shutil.rmtree(path)
        else:
            os.remove(path)
    except OSError as error:
        # Go on with the other paths, and report the failure in the exit status.
        print("could not remove %s: %s" % (path, error), file=sys.stderr)
        return False
    print("removed " + path)
    return True


def main():
    now = time.time()
    ok = True
    print(time.strftime("%Y-%m-%d %H:%M:%S"), "dry run" if DRY else "")
    if os.path.isdir(PROJECTS):
        for name in sorted(os.listdir(PROJECTS)):
            path = os.path.join(PROJECTS, name)
            if not os.path.isdir(path) or os.path.islink(path):
                continue
            if has_content(path) or now - newest_mtime(path) < MIN_AGE:
                continue
            ok = remove(path) and ok
    if os.path.isdir(BACKUPS):
        for name in sorted(os.listdir(BACKUPS)):
            path = os.path.join(BACKUPS, name)
            if not (name.startswith("projects-audit-") and name.endswith(".tar.gz")):
                continue
            if os.path.isfile(path) and now - os.lstat(path).st_mtime > BACKUP_AGE:
                ok = remove(path) and ok
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
