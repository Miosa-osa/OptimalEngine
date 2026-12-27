"""Optional adapters for popular agent frameworks.

The adapter modules import their respective frameworks lazily so the
core SDK has zero hard dependencies on OpenAI Agents or LangChain. Install
the corresponding extras from the repository root::

    python -m pip install "./sdks/python[openai]"
    python -m pip install "./sdks/python[langchain]"
"""

from __future__ import annotations

__all__: list[str] = []
