"""`desktop-contacts extract`: run the model-assisted extractors under one set of call caps."""

from __future__ import annotations

from backend import ContactError
import llm

WHAT = ("signatures", "facts", "all")


def extract(store, what) -> dict:
    if what not in WHAT:
        raise ContactError("invalid_request", f"what must be one of: {', '.join(WHAT)}")
    import facts
    import signatures
    run = llm.Run()
    result = {"what": what}
    # Facts first: they are incremental and cheap, so the signature backlog cannot starve them.
    for name, module in (("facts", facts), ("signatures", signatures)):
        if what not in (name, "all"):
            continue
        try:
            result[name] = module.extract(store, run)
        except ContactError as exc:
            result[name] = {"error": {"code": exc.code, "message": exc.message}}
        except Exception as exc:  # a bug in one module must not lose the other's results
            result[name] = {"error": {"code": "internal", "message": f"{type(exc).__name__}: {exc}"}}
    summary = run.summary()
    result.update({"calls": summary["calls"], "failed_calls": summary["failed"],
                   "tokens": {"input": summary["input_tokens"], "output": summary["output_tokens"]},
                   "cost_usd": summary["cost_usd"], "capped": summary["capped"],
                   "calls_today": summary["calls_today"], "caps": summary["caps"]})
    return result
