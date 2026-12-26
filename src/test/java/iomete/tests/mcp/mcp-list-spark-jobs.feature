@lock=api
Feature: MCP server - list_spark_jobs lists the Spark jobs of a domain

  list_spark_jobs reads the platform's Spark job listing for a domain, paged. The tool is hidden
  unless the server runs with MCP_SPARK_JOBS_TOOLS_ENABLED=true, a setting no platform API shows,
  so the feature asks tools/list: it skips with a log line where the tool is not listed, and fails
  there when IOMETE_REQUIRE_SPARK_JOBS_TOOL=true. Jobs are created and deleted through the suite's
  own helpers, named after the run, and every listing is narrowed to them with `search`.

  Background:
    * url baseUrl
    * if (!platformAtLeast('4.0.0')) { karate.log('MCP ships from 4.0.0, skipping on ' + platformVersion); karate.abort() }
    * if (!mcpServerEnabled) { karate.log('MCP is off on this environment, skipping'); karate.abort() }
    # the flag turns on the server and its /mcp route together, so a wrong answer here is a fault
    Given url mcpBaseUrl
    And path 'mcp', 'version'
    When method get
    Then status 200
    And match response.service == 'iom-mcp-server'
    * url baseUrl
    * read('classpath:iomete/helpers/mcp/require-tool.js')('list_spark_jobs', 'IOMETE_REQUIRE_SPARK_JOBS_TOOL')
    * def callTool = function(args, allowToolError){ return karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: 'list_spark_jobs', args: args, allowToolError: !!allowToolError }) }
    * def jobPrefix = 'karate-mcp-jobs-' + runId
    * def jobNames = []
    # a job the scenario created is deleted whatever the outcome; a repeat of `make test-one` keeps the run id,
    # so createJob removes a job of an earlier attempt before creating it
    * def deleteJob = function(name){ karate.call('classpath:iomete/helpers/job/delete-job.feature', { name: name }) }
    * def deleteJobs = function(){ for (var i = 0; i < jobNames.length; i++) deleteJob(jobNames[i]) }
    * def createJob = function(suffix){ var name = jobPrefix + '-' + suffix; jobNames.push(name); deleteJob(name); return karate.call('classpath:iomete/helpers/job/create-job.feature', { name: name }) }
    * configure afterScenario = function(){ deleteJobs() }

  Scenario: a job the test created is listed with its identity and no configuration
    * def job = createJob('a')
    * def listed = callTool({ domain: domain, search: jobNames[0] })
    * def rows = listed.structuredContent.jobs.filter(function(j){ return j.name == jobNames[0] })
    * match rows == '#[1]'
    * match rows[0] contains { job_id: '#(job.jobId)', name: '#(jobNames[0])', job_type: 'MANUAL', schedule: null, suspend: false, tags: '#[]' }
    * match rows[0] contains { namespace: '#string', created_by: '#string', created_at: '#string', flow: '#string', priority: '#present' }
    * match rows[0] contains { data_plane: '#present', job_user: '#present', description: '#present', updated_by: '#present', updated_at: '#present' }
    # the job's configuration is never part of a row
    * match rows[0].template == '#notpresent'
    * match listed.structuredContent.resolved_domain.id == domain
    * match listed.structuredContent.pagination.total_count == 1

  Scenario: limit pages the listing by name and the cursor walks to the end
    * def unused = createJob('b')
    * def unused = createJob('c')
    * def unused = createJob('a')
    * def names = jobNames.slice().sort()
    * def first = callTool({ domain: domain, search: jobPrefix, sort_by: 'name', sort_order: 'asc', limit: 2 }).structuredContent
    * def firstTwo = names.slice(0, 2)
    * match first.jobs[*].name == firstTwo
    * match first.pagination.total_count == 3
    * match first.pagination.next_cursor == '#string'
    * def second = callTool({ domain: domain, search: jobPrefix, sort_by: 'name', sort_order: 'asc', limit: 2, cursor: first.pagination.next_cursor }).structuredContent
    * def lastOne = names.slice(2)
    * match second.jobs[*].name == lastOne
    * match second.pagination.total_count == 3
    * match second.pagination contains { next_cursor: '#notpresent' }

  Scenario: an error from the platform reaches the caller with its message and status
    The tool lets a data plane name through unchecked, so the platform's own 400 for an unknown one
    is what comes back: its message unchanged, its status in the details.
    * def failed = callTool({ domain: domain, data_plane: 'karate-no-such-plane-' + runId }, true)
    * match failed.result.isError == true
    * match failed.structuredContent.code == 'error.execution'
    # the platform's wording is its own; the message only has to carry the name that was sent
    * match failed.structuredContent.message contains 'karate-no-such-plane-' + runId
    * match failed.structuredContent.details contains { status: 400 }
