"""Python SDK for Optimal Engine, the data and knowledge engine behind MIOSA.

Read collections in a workspace with a scoped key::

    import os
    from optimal_engine import OptimalEngine

    with OptimalEngine(
        base_url=os.environ["OPTIMAL_ENGINE_URL"],
        api_key=os.environ["OPTIMAL_ENGINE_API_KEY"],
        workspace=os.environ["OPTIMAL_WORKSPACE"],
    ) as client:
        print([item["name"] for item in client.data.list_collections()])

For asynchronous applications, use AsyncOptimalEngine and await the same call.
"""

from __future__ import annotations

from ._async_client import AsyncOptimalEngine
from ._client import OptimalEngine
from .data import (
    AsyncCollection,
    AsyncDataResource,
    Collection,
    DataRecord,
    DataResource,
    FileRange,
    QueryResult,
)
from .exceptions import (
    APIConnectionError,
    APIStatusError,
    APITimeoutError,
    AuthenticationError,
    BadRequestError,
    ConflictError,
    InternalServerError,
    NotFoundError,
    OptimalEngineError,
    PermissionDeniedError,
    RateLimitError,
    ValidationError,
)
from .types import (
    AskResult,
    Bandwidth,
    Citation,
    Contradiction,
    ContradictionList,
    GrepMatch,
    GrepResponse,
    Memory,
    MemoryList,
    MemoryRelation,
    MemoryRelations,
    MemoryVersions,
    Profile,
    ResponseFormat,
    Scale,
    SearchResponse,
    SearchResult,
    Status,
    Subscription,
    SubscriptionList,
    SubscriptionScope,
    SurfaceEvent,
    WikiList,
    WikiPage,
    WikiPageSummary,
    Workspace,
    WorkspaceConfig,
    WorkspaceList,
    WorkspaceStatus,
)

__version__ = "0.1.0"

__all__ = [
    # Clients
    "AsyncOptimalEngine",
    "OptimalEngine",
    # App data
    "AsyncCollection",
    "AsyncDataResource",
    "Collection",
    "DataRecord",
    "DataResource",
    "FileRange",
    "QueryResult",
    # Exceptions
    "APIConnectionError",
    "APIStatusError",
    "APITimeoutError",
    "AuthenticationError",
    "BadRequestError",
    "ConflictError",
    "InternalServerError",
    "NotFoundError",
    "OptimalEngineError",
    "PermissionDeniedError",
    "RateLimitError",
    "ValidationError",
    # Types
    "AskResult",
    "Bandwidth",
    "Citation",
    "Contradiction",
    "ContradictionList",
    "GrepMatch",
    "GrepResponse",
    "Memory",
    "MemoryList",
    "MemoryRelation",
    "MemoryRelations",
    "MemoryVersions",
    "Profile",
    "ResponseFormat",
    "Scale",
    "SearchResponse",
    "SearchResult",
    "Status",
    "Subscription",
    "SubscriptionList",
    "SubscriptionScope",
    "SurfaceEvent",
    "WikiList",
    "WikiPage",
    "WikiPageSummary",
    "Workspace",
    "WorkspaceConfig",
    "WorkspaceList",
    "WorkspaceStatus",
    "__version__",
]
