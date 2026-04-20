"""
Compatibility shim for nose 1.3.7 on Python 3.10+.

nose1 (last release: 2015) references `collections.Callable`, `Mapping`,
etc. directly. Python 3.10 removed those aliases — they only exist under
`collections.abc` now. Without this shim, `nosetests --collect-only`
crashes with `AttributeError: module 'collections' has no attribute
'Callable'` before discovering any tests.

Loaded automatically via the companion `nose_compat.pth` file (Python's
site.py executes `import` lines from .pth files at interpreter startup).
We use a .pth instead of sitecustomize.py because the system already
ships /usr/lib/python3.10/sitecustomize.py which shadows any same-name
file in this venv's site-packages.

If the test suite is ever ported to nose2 or pytest, this file (and
the .pth) can be deleted. See plans/2026_04_20_test_suite_revival/
rationale.md for context.
"""
import collections
import collections.abc

for _name in ('Callable', 'Mapping', 'MutableMapping', 'Iterable',
              'Sequence', 'MutableSet', 'Set', 'Hashable', 'Container'):
    if not hasattr(collections, _name):
        setattr(collections, _name, getattr(collections.abc, _name))
