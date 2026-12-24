#!/usr/bin/env python3
import sys
from pathlib import Path


def replace_once(path: Path, old: str, new: str, marker: str) -> None:
    text = path.read_text(encoding="utf-8")
    if marker in text:
        return
    count = text.count(old)
    if count != 1:
        raise SystemExit(f"Expected one force-load patch location in {path}, found {count}")
    path.write_text(text.replace(old, new, 1), encoding="utf-8")


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("Usage: apply_force_load.py <temporary-common-kernel-tree>")

    common = Path(sys.argv[1]).resolve()
    main_c = common / "kernel/module/main.c"
    version_c = common / "kernel/module/version.c"
    if not main_c.is_file() or not version_c.is_file():
        raise SystemExit(f"Kernel module-loader sources not found in {common}")

    replace_once(
        main_c,
        '''\t} else if (!same_magic(modmagic, vermagic, info->index.vers)) {
\t\tpr_err("%s: version magic '%s' should be '%s'\\n",
\t\t       info->name, modmagic, vermagic);
\t\treturn -ENOEXEC;
\t}''',
        '''\t} else if (!same_magic(modmagic, vermagic, info->index.vers)) {
\t\tconst char *modmagic_features = strchr(modmagic, ' ');
\t\tconst char *vermagic_features = strchr(vermagic, ' ');

\t\tif (!modmagic_features || !vermagic_features ||
\t\t    strcmp(modmagic_features, vermagic_features) != 0) {
\t\t\tpr_err("%s: version magic '%s' should be '%s'\\n",
\t\t\t       info->name, modmagic, vermagic);
\t\t\treturn -ENOEXEC;
\t\t}
\t\tpr_warn("%s: version magic '%s' differs from '%s' only by release; "
\t\t\t"force-loading\\n", info->name, modmagic, vermagic);
\t\terr = try_to_force_load(mod, "release-only vermagic mismatch");
\t\tif (err)
\t\t\treturn err;
\t}''',
        "force-loading\\n",
    )

    replace_once(
        version_c,
        '''bad_version:
\tpr_warn("%s: disagrees about version of symbol %s\\n", info->name, symname);
\treturn 0;
}''',
        '''bad_version:
\tpr_warn("%s: disagrees about version of symbol %s; force-loading\\n",
\t\tinfo->name, symname);
\treturn try_to_force_load(mod, "symbol version mismatch") == 0;
}''',
        "symbol version mismatch",
    )


if __name__ == "__main__":
    main()
