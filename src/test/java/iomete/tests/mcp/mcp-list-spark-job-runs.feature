@lock=job
Feature: MCP server - list_spark_job_runs lists the runs of one Spark job

  list_spark_job_runs reads the platform's run listing for one job, newest first. It is hidden
  unless the server runs with MCP_SPARK_JOBS_TOOLS_ENABLED=true, a setting no platform API shows,
  so the feature asks tools/list: it skips with a log line where the tool is not listed, and fails
  there when IOMETE_REQUIRE_SPARK_JOBS_TOOL=true (the one flag that turns on list_spark_jobs too).
  Jobs and runs are created through the suite's own helpers and named after the run, and every
  listing is narrowed to the scenario's own job. Whatever a scenario started is killed and its job
  deleted afterwards.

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
    * read('classpath:iomete/helpers/mcp/require-tool.js')('list_spark_job_runs', 'IOMETE_REQUIRE_SPARK_JOBS_TOOL')
    * def callTool = function(args, allowToolError){ return karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: 'list_spark_job_runs', args: args, allowToolError: !!allowToolError }) }
    * def jobPrefix = 'karate-mcp-runs-' + runId
    * def jobs = []
    # createJob reuses a job a repeat of `make test-one` left under the same run id, and its runs
    # are killed on the way in, so a stale active run cannot be what a scenario finds
    * def createJob = function(suffix){ var name = jobPrefix + '-' + suffix; var job = karate.call('classpath:iomete/helpers/job/create-job.feature', { name: name }); jobs.push({ name: name, jobId: job.jobId }); karate.call('classpath:iomete/helpers/job/kill-active-runs.feature', { jobId: job.jobId }); return job }
    # a job is refused deletion while a run is active, so its runs are killed first
    * def deleteJobs = function(){ for (var i = 0; i < jobs.length; i++) { karate.call('classpath:iomete/helpers/job/kill-active-runs.feature', { jobId: jobs[i].jobId }); karate.call('classpath:iomete/helpers/job/delete-job.feature', { name: jobs[i].name }) } }
    * configure afterScenario = function(){ deleteJobs() }
    # a scenario captures `since` once, before it starts its run, so the run's creation time cannot fall before the
    # window however long the scenario waits; the 10 minutes absorb the clock difference between this machine and the platform
    * def secondsFromNow = function(seconds){ return java.time.Instant.now().plusSeconds(seconds).toString() }
    # retries fn until done(result) holds, about every 2 s, and returns the last result
    * def retryUntil = function(fn, done, attempts){ var r = null; for (var i = 0; i < attempts; i++) { r = fn(); if (done(r)) return r; java.lang.Thread.sleep(2000) } return r }

  Scenario: a run the test started is listed in its time window
    * def job = createJob('a')
    * def since = secondsFromNow(-600)
    # started and left running: the run only has to be listed, not to finish
    Given path 'api/v1/domains/' + domain + '/spark/jobs', job.jobId, 'runs'
    And request {}
    When method post
    Then status 200
    * def runStarted = response.id
    # the platform records a run a moment after the submit answers, so list until it appears; a run that never does fails below
    * def ownRows = function(r){ return r.structuredContent.runs.filter(function(x){ return x.run_id == runStarted }) }
    * def listed = retryUntil(() => callTool({ domain: domain, job_id: job.jobId, start: since, end: secondsFromNow(600) }), (r) => ownRows(r).length == 1, 15)
    * def rows = ownRows(listed)
    * match rows == '#[1]'
    * match rows[0] contains { job_id: '#(job.jobId)', job_type: 'MANUAL', status: '#string', created_by: '#string', created_at: '#present', termination_time: '#present', tags: '#[]' }
    # a run is named after its job with a suffix, whose exact format is not pinned here
    * match rows[0].name == '#? _.startsWith(jobs[0].name)'
    * match listed.structuredContent.resolved_domain.id == domain
    * match listed.structuredContent.pagination.total_count == '#number'

  Scenario: the status filter lists a run under its own status and not under another
    The run is waited out first, because a terminal status never changes: the filter is then
    checked against a status the run holds for good, and against another final status it cannot
    hold, so it cannot flake while the run moves.
    * def job = createJob('b')
    * def since = secondsFromNow(-600)
    * def finished = karate.call('classpath:iomete/helpers/job/run-job.feature', { jobId: job.jobId })
    * def runDone = finished.startedId
    * def window = ({ domain: domain, job_id: job.jobId, start: since, end: secondsFromNow(600) })
    * def listRuns = function(extra){ return callTool(karate.merge(window, extra)).structuredContent.runs }
    * def unfiltered = retryUntil(() => listRuns({}), (rs) => rs.some(function(x){ return x.run_id == runDone }), 15).filter(function(r){ return r.run_id == runDone })
    * match unfiltered == '#[1]'
    * def ownStatus = unfiltered[0].status
    * def finals = ['COMPLETED', 'FAILED', 'ABORTED', 'SUBMISSION_FAILED']
    * match finals contains ownStatus
    * def other = finals.filter(function(s){ return s != ownStatus })[0]
    * match other == '#string'
    * def same = listRuns({ status: [ownStatus] })
    * match same[*].run_id contains runDone
    * match each same contains { status: '#(ownStatus)' }
    * def otherRuns = listRuns({ status: [other] })
    * match otherRuns[*].run_id !contains runDone

  Scenario: a job id that names no job lists nothing, as the admin
    The suite calls as the admin, and for the admin the platform answers an empty page, not an error,
    for a job it does not know. For any other user the platform checks the job's VIEW permission first.
    * def noJob = callTool({ domain: domain, job_id: java.util.UUID.randomUUID().toString() })
    * match noJob.result.isError == '#notpresent'
    * match noJob.structuredContent.runs == []
    * match noJob.structuredContent.pagination.total_count == 0
