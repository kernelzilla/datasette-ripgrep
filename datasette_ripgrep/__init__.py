from datasette import hookimpl
from datasette.utils.asgi import Response, Forbidden
import asyncio
import json
import mimetypes
from pathlib import Path
import shutil
import urllib

# Search engines that may be selected through configuration or the
# "engine" query string argument. Each maps to a binary that is executed.
ENGINES = ("rg", "rga")


async def run_ripgrep(
    pattern,
    path,
    globs=None,
    time_limit=1.0,
    max_lines=2000,
    ignore=False,
    literal=False,
    context=2,
    engine="rg",
    rga_accurate=False,
):
    if engine not in ENGINES:
        raise ValueError("Unknown engine: {}".format(engine))
    args = ["-e", pattern, path, "--json"]
    if engine == "rga" and rga_accurate:
        args.append("--rga-accurate")
    if context:
        args.extend(["-C", str(context)])
    if ignore:
        args.append("-i")
    if literal:
        args.append("-F")
    if globs:
        for glob in globs:
            args.extend(["--glob", glob])
    proc = await asyncio.create_subprocess_exec(
        engine,
        *args,
        stdout=asyncio.subprocess.PIPE,
        stdin=asyncio.subprocess.PIPE,
        limit=1024 * 1024,
        cwd=path,
    )
    max_lines_hit = False
    time_limit_hit = False
    results = []

    async def inner(results):
        nonlocal max_lines_hit
        while True:
            try:
                line = await proc.stdout.readline()
            except (asyncio.exceptions.LimitOverrunError, ValueError):
                # Skip 'Separator is not found, and chunk exceed the limit' lines
                continue
            if line == b"":
                break
            try:
                results.append(json.loads(line))
            except json.decoder.JSONDecodeError:
                # Usually this means a really long line which was
                # truncated as invalid JSON
                print(line)
            if len(results) >= max_lines:
                max_lines_hit = True
                break

    results = []

    try:
        await asyncio.wait_for(inner(results), timeout=time_limit)
    except asyncio.TimeoutError:
        time_limit_hit = True
    try:
        proc.kill()
    except OSError:
        # Ignore 'no such process' error
        pass
    # We should have accumulated some results anyway
    return results, time_limit_hit


async def ripgrep(request, datasette):
    await check_permission(request, datasette)
    pattern = (request.args.get("pattern") or "").strip()
    ignore = request.args.get("ignore")
    literal = request.args.get("literal")
    globs = [g.strip() for g in request.args.getlist("glob") if g.strip()]

    config = datasette.plugin_config("datasette-ripgrep") or {}
    time_limit = config.get("time_limit") or 1.0
    max_lines = config.get("max_lines") or 2000
    path = config.get("path")
    if not path:
        return Response.html("The path plugin configuration is required.", status=500)

    engine = request.args.get("engine") or config.get("engine") or "rg"
    if engine not in ENGINES:
        return Response.html(
            "Unknown engine: {}. Expected one of: {}".format(
                engine, ", ".join(ENGINES)
            ),
            status=400,
        )
    if not shutil.which(engine):
        return Response.html(
            "The '{}' executable is not installed or is not on the PATH.".format(
                engine
            ),
            status=500,
        )

    results = []
    time_limit_hit = False
    if pattern:
        results, time_limit_hit = await run_ripgrep(
            pattern,
            path,
            globs=globs,
            time_limit=time_limit,
            max_lines=max_lines,
            ignore=ignore,
            literal=literal,
            engine=engine,
            rga_accurate=config.get("rga_accurate") or False,
        )

    def fix_path(path_):
        return str(Path(path_).relative_to(path))

    try:
        widest_line_number = len(
            str(
                max(
                    result["data"]["line_number"]
                    for result in results
                    # rga emits "line_number": null - only count real numbers
                    if result["data"].get("line_number")
                )
            )
        )
    except ValueError:
        # max() arg is an empty sequence
        widest_line_number = 1

    return Response.html(
        await datasette.render_template(
            "ripgrep.html",
            {
                "pattern": pattern,
                "results": results,
                "fix_path": fix_path,
                "time_limit_hit": time_limit_hit,
                "url_quote": urllib.parse.quote,
                "literal": literal,
                "ignore": ignore,
                "globs": globs,
                "engine": engine,
                "rga_available": shutil.which("rga") is not None,
                "widest_line_number": widest_line_number,
            },
            request=request,
        )
    )


async def view_file(request, datasette):
    await check_permission(request, datasette)
    config = datasette.plugin_config("datasette-ripgrep") or {}
    subpath = urllib.parse.unquote(request.url_vars["subpath"])
    path = config.get("path")
    if not path:
        return Response.html("The path plugin configuration is required.", status=500)
    root = Path(path).resolve()
    filepath = (root / subpath).resolve()
    # Make absolutely sure it's still inside the root
    if not filepath.is_relative_to(root):
        return Response.html("File must be inside path directory", status=403)
    if not filepath.exists():
        return Response.text("File not found: {}".format(subpath), status=404)
    try:
        content = filepath.read_text()
    except UnicodeDecodeError:
        # Binary file (PDF, Office document, archive ...) - serve it raw
        # so it can be viewed or downloaded instead of crashing
        content_type = (
            mimetypes.guess_type(str(filepath))[0] or "application/octet-stream"
        )
        return Response(filepath.read_bytes(), content_type=content_type)
    lines = content.split("\n")
    widest_line_number = len(str(len(lines) + 1))
    return Response.html(
        await datasette.render_template(
            "ripgrep_view_file.html",
            {
                "subpath": subpath,
                "lines": enumerate(lines),
                "widest_line_number": widest_line_number,
            },
            request=request,
        )
    )


async def check_permission(request, datasette):
    can_view = await datasette.allowed(
        action="view-instance",
        actor=request.actor,
    )
    if not can_view:
        raise Forbidden("view-instance denied")


@hookimpl
def register_routes():
    return (
        ("^/-/ripgrep$", ripgrep),
        ("^/-/ripgrep/view/(?P<subpath>.*)$", view_file),
    )


@hookimpl
def menu_links(datasette, actor):
    config = datasette.plugin_config("datasette-ripgrep") or {}
    if not config.get("path"):
        return
    return [
        {"href": datasette.urls.path("/-/ripgrep"), "label": "ripgrep search"},
    ]
