// Stops a scenario whose MCP tool the server does not list, for tools that are hidden behind a
// server setting no platform API exposes (list_spark_jobs: MCP_SPARK_JOBS_TOOLS_ENABLED).
// The one exact condition is "tools/list lacks the tool": it skips with a log line, and fails
// instead when the environment variable named by requireVar is 'true', which a target known to
// run the setting on sets, so a missing tool there cannot pass as a skip.
// Call it from a Background, after the MCP server is known to be up:
//   * read('classpath:iomete/helpers/mcp/require-tool.js')('list_spark_jobs', 'IOMETE_REQUIRE_SPARK_JOBS_TOOL')
function(toolName, requireVar) {
  var listed = karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { method: 'tools/list' }).result.tools;
  if (listed.some(function(t) { return t.name == toolName; })) return;
  if (java.lang.System.getenv(requireVar) == 'true') {
    karate.fail(requireVar + ' is set, but the MCP server does not list ' + toolName + ': is its enabling setting on?');
  }
  karate.log('MCP does not list ' + toolName + ' (hidden unless its server setting is on), skipping; set ' + requireVar + '=true to fail instead');
  karate.abort();
}
