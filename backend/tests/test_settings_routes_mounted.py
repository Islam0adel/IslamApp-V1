# backend/tests/test_settings_routes_mounted.py
"""كل راوتر في app/routes لازم يكون مربوط فعليًا في التطبيق.

اختبارات test_code_defaults.py بتنادي دوال الراوتر مباشرة، فلو الراوتر مش
مربوط في main.py الاختبارات بتعدّي والتطبيق بيرجّع 404 على
PUT /settings/code-defaults/{company} — وده اللي حصل فعلًا.
الاختبار ده بيقرأ جدول المسارات الحقيقي من التطبيق نفسه.
"""
import importlib
import pkgutil

from fastapi.routing import APIRoute


def _mounted_paths():
    from app.main import app

    return app.openapi()["paths"]


def test_code_defaults_routes_are_mounted():
    paths = _mounted_paths()
    path = "/settings/code-defaults/{company_code}"
    assert path in paths, sorted(p for p in paths if p.startswith("/settings"))
    assert {"get", "put"} <= set(paths[path]), list(paths[path])


def test_every_router_module_is_mounted():
    """يمنع تكرار نفس العطل: ملف راوتر موجود ومش مربوط."""
    from app import routes as routes_pkg

    mounted = list(_mounted_paths().keys())
    missing = {}
    for module_info in pkgutil.iter_modules(routes_pkg.__path__):
        module = importlib.import_module(f"app.routes.{module_info.name}")
        router = getattr(module, "router", None)
        if router is None:
            continue
        # مسارات WebSocket مش بتظهر في openapi
        declared = [
            route.path
            for route in getattr(router, "routes", [])
            if isinstance(route, APIRoute)
        ]
        unmounted = [p for p in declared if not any(m.endswith(p) for m in mounted)]
        if unmounted:
            missing[module_info.name] = unmounted
    assert missing == {}, f"راوترات مش مربوطة في main.py: {missing}"
