"""GIS failures retain business errors across the public MCP boundary."""

from unittest.mock import MagicMock

import pytest
import stargazingplacefinder as spf
from fastmcp import Client

from src.analysis_cache import AnalysisCache
from src.functions.places import impl
from src.server_instance import mcp


@pytest.mark.asyncio
@pytest.mark.parametrize(
    'error_name,code', [('NetworkError', 'NETWORK_ERROR'), ('DataError', 'EXTERNAL_API_ERROR')]
)
async def test_source_failure_is_structured_not_cached_and_recovers(monkeypatch, error_name, code):
    cache = AnalysisCache()
    finder = MagicMock()
    finder.analyze_area.side_effect = [getattr(spf, error_name)('GIS unavailable'), []]
    monkeypatch.setattr(impl, 'ANALYSIS_CACHE', cache)
    monkeypatch.setattr(impl, 'StargazingPlaceFinder', MagicMock(return_value=finder))
    args = {'south': 30, 'west': 119, 'north': 31, 'east': 120}

    async with Client(mcp._mcp) as client:
        failed = await client.call_tool('analysis_area', args)
        assert failed.is_error is False  # The business error is normal structured tool content.
        assert failed.structured_content['_meta']['status'] == 'error'
        assert failed.structured_content['error']['code'] == code
        assert 'data' not in failed.structured_content
        assert cache._cache == {}
        recovered = (await client.call_tool('analysis_area', args)).structured_content
        assert recovered['_meta']['status'] == 'success'
        assert recovered['data']['items'] == []
        assert len(cache._cache) == 1
        await client.call_tool('analysis_area', args)
    assert finder.analyze_area.call_count == 2
