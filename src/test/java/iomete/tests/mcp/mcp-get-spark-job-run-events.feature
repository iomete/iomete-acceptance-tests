@lock=job2
Feature: MCP server - get_spark_job_run_events returns the Kubernetes events of one Spark job run

  get_spark_job_run_events reads the platform's run events route, which asks Kubernetes live for
  the events of the run's driver pod and of its Spark application. Kubernetes keeps events about
  an hour and they appear once the driver pod is scheduled, so a scenario reads them right after
  the run, retrying for a while. The exact reasons and their count vary by cluster and are not pinned.
  The tool is hidden unless the server runs with MCP_SPARK_JOBS_TOOLS_ENABLED=true, a setting no
  platform API shows, so the feature asks tools/list: it skips with a log line where the tool is
  not listed, and fails there when IOMETE_REQUIRE_SPARK_JOBS_TOOL=true.
  Jobs and runs are created through the suite's own helpers. Whatever a scenario started is
  killed and its job deleted afterwards.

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
    * read('classpath:iomete/helpers/mcp/require-tool.js')('get_spark_job_run_events', 'IOMETE_REQUIRE_SPARK_JOBS_TOOL')
    * def callTool = function(args, allowToolError){ return karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: 'get_spark_job_run_events', args: args, allowToolError: !!allowToolError }) }
    * def jobPrefix = 'karate-mcp-events-' + runId
    * def jobs = []
    # createJob reuses a job a repeat of `make test-one` left under the same run id, and its runs
    # are killed on the way in, so a stale active run cannot be what a scenario finds
    * def createJob = function(suffix){ var name = jobPrefix + '-' + suffix; var job = karate.call('classpath:iomete/helpers/job/create-job.feature', { name: name, jobApi: 'v2', jobFlow: 'PRIORITY' }); jobs.push({ name: name, jobId: job.jobId }); karate.call('classpath:iomete/helpers/job/kill-active-runs.feature', { jobId: job.jobId }); return job }
    # a job is refused deletion while a run is active, so its runs are killed first
    * def deleteJobs = function(){ for (var i = 0; i < jobs.length; i++) { karate.call('classpath:iomete/helpers/job/kill-active-runs.feature', { jobId: jobs[i].jobId }); karate.call('classpath:iomete/helpers/job/delete-job.feature', { name: jobs[i].name }) } }
    * configure afterScenario = function(){ deleteJobs() }

  Scenario: a run's driver pod and Spark application events are returned
    The run is waited out first, which also leaves nothing to clean up but the job. The events
    are then read for up to 90s until some appear, and a run without any fails with a message.
    * def job = createJob('a')
    * def finished = karate.call('classpath:iomete/helpers/job/run-job.feature', { jobId: job.jobId, runJobApi: 'v2' })
    * def startedRun = finished.startedId
    * def readEvents =
      """
      function() {
        var last = null;
        for (var i = 1; i <= 18; i++) {
          last = callTool({ domain: domain, job_id: job.jobId, run_id: startedRun }).structuredContent;
          if (last.events && last.events.length > 0) return last;
          java.lang.Thread.sleep(5000);
        }
        karate.fail('get_spark_job_run_events returned no events for run ' + startedRun + ' of job ' + job.jobId + ' within 90s, last answer: ' + JSON.stringify(last));
      }
      """
    * def answer = readEvents()
    * match answer.events == '#[_ > 0]'
    * match answer.total_events == answer.events.length
    * match answer.resolved_domain.id == domain
    # the reasons and their count vary by cluster, so only the shape is pinned
    * match each answer.events contains { reason: '#string', type: '#string', note: '#string', regarding_object_kind: '#string', regarding_object_name: '#string' }
    * match each answer.events[*].regarding_object_kind == '#? _ == "Driver pod" || _ == "SparkApplication"'
    * def allowedKeys = ['event_time', 'note', 'reason', 'type', 'regarding_object_kind', 'regarding_object_name', 'event_count', 'last_observed_time']
    * def unknownKeys = function(e){ return Object.keys(e).filter(function(k){ return allowedKeys.indexOf(k) < 0 }) }
    * def stray = answer.events.map(unknownKeys).filter(function(a){ return a.length > 0 })
    * match stray == []
    # the application is the run's own: its name is the driver pod's name without the -driver suffix
    * def applications = answer.events.filter(function(e){ return e.regarding_object_kind == 'SparkApplication' })
    * match applications == '#[_ > 0]'
    * def appName = applications[0].regarding_object_name
    * def drivers = answer.events.filter(function(e){ return e.regarding_object_kind == 'Driver pod' })
    * match each drivers[*].regarding_object_name == appName + '-driver'
    * match each applications[*].regarding_object_name == appName

  Scenario: an unknown run is the platform's own not-found error, passed through
    * def job = createJob('b')
    * def unknownRun = '00000000-0000-0000-0000-000000000000'
    * def failed = callTool({ domain: domain, job_id: job.jobId, run_id: unknownRun }, true)
    * match failed.result.isError == true
    * match failed.structuredContent.code == 'error.not_found'
    # the platform's wording is not pinned, only that its message names the run asked for
    * match failed.structuredContent.message contains unknownRun
