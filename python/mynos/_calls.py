"""The served request's caller, for this thread (mynos.caller), and the
mark of a method that only reads (mynos.safe): apart from mynos._serve,
which loads more, so that a program that only calls pays nothing."""
import threading

current = threading.local()


def caller():
    """Who called the request being served by this thread (mynos.Caller),
    as the kernel says it; None outside a served request."""
    return getattr(current, "caller", None)


def safe(f):
    """Mark a served method as one that only reads: a model's tools call it
    without asking a person (mynos.ai)."""
    f.__mynos_safe__ = True
    return f
