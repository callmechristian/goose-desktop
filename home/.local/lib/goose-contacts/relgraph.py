"""The relationship graph of a person (CONTACTS-HUB.md 11.2): who they are related to, as nodes and edges.

`build(store, model)` resolves the card's relations (X-GOOSE-RELATED) the way the Relationships panel does (profiles.resolve_relation:
a merged-away contact is followed to the one that absorbed it, an archived one stays linked and dimmed, a removed one keeps its
stored name, free text stays text) and returns:

    nodes   [{id, uid, name, state, tier, contact_kind, kinds, kind, label, family, contact, archived, age?, degree}]
            id "self" is the person; every other id is the live uid, or "text:<name>" for people who are not contacts.
            Two relations to the same person (a friend who is also a colleague) are one node with both kinds.
    edges   [{a, b, kind, label, style, degree}] style "family" or "friend" (the legend: family, friends in contacts); a
            person who is not a contact is told apart by the node (`contact: false`), not the edge. degree 1 joins the person
            to a node; degree 2 joins two nodes (second-degree links).
    more    relations left out past MAX_NODES.

Second-degree links stay cheap: for each related contact the card's own X-GOOSE-RELATED is read, one level deep, and an edge is
drawn only between two people already in the graph (a partner and the kids, two friends who know each other); never a new node.
Self references (a relation that resolves to the person itself, including through a merge) are dropped.
Op `graph {uid}` returns `{graph}`.
"""

from __future__ import annotations

from datetime import date

import backend
import profile_schema
import profiles

MAX_NODES = 24
FAMILY_KINDS = ("partner", "spouse", "ex", "parent", "child", "sibling", "cousin", "in-law", "godparent", "relative")
KIND_ORDER = {kind: index for index, kind in enumerate(FAMILY_KINDS + ("friend", "colleague", "boss", "manager", "neighbour", "flatmate", "other"))}
KIND_LABELS = {item["key"]: item["label"] for item in profile_schema.VOCAB["relation_kinds"]}
LINKED = ("contact", "redirected", "archived")


def fold(text: str) -> str:
    return " ".join(str(text or "").casefold().split())


def style_of(kind: str) -> str:
    return "family" if kind in FAMILY_KINDS else "friend"


def load_model(store, uid: str):
    """The model of a live card by uid (no photo), None when it is not there."""
    if not uid or not profile_schema.UID_LIKE.fullmatch(uid):
        return None
    path = store.vdir / f"{uid}.vcf"
    if not path.is_file():
        return None
    try:
        return backend.card_model(store.read_card(path), uid, with_photo=False)
    except backend.ContactError:
        return None


def node_id(resolved: dict) -> str:
    if resolved["state"] in LINKED and resolved["uid"]:
        return resolved["uid"]
    return "text:" + fold(resolved["name"] or resolved["value"])


def build(store, model: dict, now: date | None = None, second_degree: bool = True) -> dict:
    now = now or date.today()
    own = model["uid"]
    nodes: dict = {}
    order: list = []
    edges: list = []
    dropped = 0
    kids = {fold(entry.get("value", "")): entry.get("year", "") for entry in model.get("kids", [])}
    for entry in model.get("relations", []):
        resolved = profiles.resolve_relation(store, entry, own)
        if resolved["self_reference"] or (resolved["uid"] and resolved["uid"] == own):
            continue
        identifier = node_id(resolved)
        kind = resolved["kind"] or "friend"
        if identifier in nodes:
            known = nodes[identifier]
            if kind not in known["kinds"]:
                known["kinds"].append(kind)
            edges.append({"a": "self", "b": identifier, "kind": kind, "label": KIND_LABELS.get(kind, kind.capitalize()),
                          "style": style_of(kind), "degree": 1})
            continue
        if len(nodes) >= MAX_NODES:
            dropped += 1
            continue
        linked = resolved["state"] in LINKED
        node = {"id": identifier, "uid": resolved["uid"] if linked else "", "name": resolved["name"], "state": resolved["state"],
                "tier": resolved["tier"] if linked else "", "contact_kind": resolved["contact_kind"], "kinds": [kind],
                "contact": linked, "archived": resolved["state"] == "archived", "degree": 1}
        born = kids.get(fold(resolved["name"])) if not linked and kind == "child" else ""
        if born and born.isdigit() and 0 <= now.year - int(born) < 120:
            node["age"] = now.year - int(born)
        nodes[identifier] = node
        order.append(identifier)
        edges.append({"a": "self", "b": identifier, "kind": kind, "label": KIND_LABELS.get(kind, kind.capitalize()),
                      "style": style_of(kind), "degree": 1})
    for node in nodes.values():
        primary = sorted(node["kinds"], key=lambda k: KIND_ORDER.get(k, 99))[0]
        node["kind"] = primary
        node["family"] = primary in FAMILY_KINDS
        node["label"] = " · ".join(KIND_LABELS.get(k, k.capitalize()) for k in sorted(node["kinds"], key=lambda k: KIND_ORDER.get(k, 99)))
        if "age" in node:
            node["label"] += f" · {node['age']}"
    ordered = sorted(order, key=lambda i: (KIND_ORDER.get(nodes[i]["kind"], 99), order.index(i)))
    result = [{"id": "self", "uid": own, "name": model["fn"], "state": "self", "tier": model["tier"], "contact_kind": model["kind"],
               "kinds": [], "kind": "", "label": "", "family": False, "contact": True, "archived": False, "degree": 0}]
    result.extend(nodes[i] for i in ordered)
    if second_degree:
        edges.extend(second_degree_edges(store, own, nodes, edges))
    return {"uid": own, "center": "self", "nodes": result, "edges": edges, "more": dropped, "empty": len(result) == 1}


def second_degree_edges(store, own: str, nodes: dict, first: list) -> list:
    """Edges between two people of the graph, read from the cards of the related contacts (one level, never new nodes)."""
    found, seen = [], set()
    for node in list(nodes.values()):
        if not node["contact"] or not node["uid"]:
            continue
        other = load_model(store, node["uid"])
        if other is None:
            continue
        for entry in other.get("relations", []):
            resolved = profiles.resolve_relation(store, entry, other["uid"])
            if resolved["self_reference"] or resolved["uid"] == own:
                continue
            target = node_id(resolved)          # a free-text kid of two cards is the same "text:<name>" node
            if target == node["id"] or target not in nodes:
                continue
            key = frozenset((node["id"], target))
            kind = resolved["kind"] or "friend"
            if key in seen:
                continue
            seen.add(key)
            found.append({"a": node["id"], "b": target, "kind": kind, "label": KIND_LABELS.get(kind, kind.capitalize()),
                          "style": style_of(kind), "degree": 2})
    return found


def for_uid(store, uid, archived: bool = False, now: date | None = None) -> dict:
    """Op `graph`: the relationship graph of a stored card; a business has none."""
    if not isinstance(uid, str) or not uid:
        raise backend.ContactError("invalid_request", "graph needs a uid")
    model = store.detail(uid, archived)
    if model["kind"] == "business":
        return {"graph": None}
    return {"graph": build(store, model, now)}
