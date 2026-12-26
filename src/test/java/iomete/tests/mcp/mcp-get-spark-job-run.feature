@lock=job
Feature: MCP server - get_spark_job_run reads one Spark job run with its secrets masked

  get_spark_job_run reads the platform's run detail route (always with redact=true) and returns the
  run and the configuration it ran with. It is hidden unless the server runs with
  MCP_SPARK_JOBS_TOOLS_ENABLED=true, a setting no platform API shows, so the feature asks
  tools/list: it skips with a log line where the tool is not listed, and fails there when
  IOMETE_REQUIRE_SPARK_JOBS_TOOL=true (the one flag that turns on the other Spark job tools too).
  Jobs and runs are created through the suite's own helpers and named after the run. Whatever a
  scenario started is killed and its job deleted afterwards.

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
    * read('classpath:iomete/helpers/mcp/require-tool.js')('get_spark_job_run', 'IOMETE_REQUIRE_SPARK_JOBS_TOOL')
    * def callTool = function(args, allowToolError){ return karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: 'get_spark_job_run', args: args, allowToolError: !!allowToolError }) }
    * def jobsPath = 'api/v2/domains/' + domain + '/spark/jobs'
    * def jobPrefix = 'karate-mcp-run-' + runId
    * def jobs = []
    # createJob reuses a job a repeat of `make test-one` left under the same run id, and its runs
    # are killed on the way in, so a stale active run cannot be what a scenario finds
    * def createJob = function(suffix){ var name = jobPrefix + '-' + suffix; var job = karate.call('classpath:iomete/helpers/job/create-job.feature', { name: name, jobApi: 'v2', jobFlow: 'PRIORITY' }); jobs.push({ name: name, jobId: job.jobId }); karate.call('classpath:iomete/helpers/job/kill-active-runs.feature', { jobId: job.jobId }); return job }
    # a job is refused deletion while a run is active, so its runs are killed first
    * def deleteJobs = function(){ for (var i = 0; i < jobs.length; i++) { karate.call('classpath:iomete/helpers/job/kill-active-runs.feature', { jobId: jobs[i].jobId }); karate.call('classpath:iomete/helpers/job/delete-job.feature', { name: jobs[i].name }) } }
    * configure afterScenario = function(){ deleteJobs() }

  Scenario: a finished run is returned with its identity, its status and its configuration
    The run is waited out first: a queued priority-flow run has no configuration yet, and a
    terminal status never changes. The config values are the ones the run was submitted with.
    * def job = createJob('a')
    * def overrides = { arguments: ['3'], envVars: { MCP_KARATE_MODE: 'prod' }, javaOptions: '-Dmcp.karate.mode=prod', sparkConf: { 'spark.mcp.karate.mode': 'prod' } }
    * def finished = karate.call('classpath:iomete/helpers/job/run-job.feature', { jobId: job.jobId, runJobApi: 'v2', runOverrides: overrides })
    * def startedRun = finished.startedId
    * def got = callTool({ domain: domain, job_id: job.jobId, run_id: startedRun })
    * def run = got.structuredContent
    # the platform adds fields as a run moves, so only the keys a run always has are pinned
    * match run contains { run_id: '#(startedRun)', job_id: '#(job.jobId)', job_name: '#(jobs[0].name)', status: '#string', config: '#object', created_at: '#present', created_by: '#string' }
    * match ['COMPLETED', 'FAILED', 'ABORTED', 'SUBMISSION_FAILED'] contains run.status
    * match run.resolved_domain.id == domain
    # the platform's own key names, with the non-secret values intact
    * match run.config.arguments == ['3']
    * match run.config.envVars.MCP_KARATE_MODE == 'prod'
    * match run.config.sparkConf['spark.mcp.karate.mode'] == 'prod'
    * match run.config.javaOptions contains '-Dmcp.karate.mode=prod'

  Scenario: the secrets of a run are masked in the tool's answer and not in the platform's plain read
    An environment's admin patterns can mask a Spark setting or an environment variable even
    without redact, so those two only prove the mask shows. The Java option is the proof: the
    platform masks it only with redact=true, so the plain read below must return it as sent,
    or this scenario could pass on a platform that masks nothing, or everything.
    # the MCP server always asks for redact, but an older platform ignores it
    * if (!platformAtLeast('4.2.0')) { karate.log('platform ' + platformVersion + ' predates redact on the run detail route, skipping'); karate.abort() }
    * def job = createJob('b')
    * def secret = 'hunter2-' + runId
    * def secretOption = '-Dmcp.karate.password=' + secret
    * def overrides = { envVars: { MCP_KARATE_PASSWORD: '#(secret)' }, javaOptions: '#(secretOption)', sparkConf: { 'spark.mcp.karate.password': '#(secret)' } }
    * def finished = karate.call('classpath:iomete/helpers/job/run-job.feature', { jobId: job.jobId, runJobApi: 'v2', runOverrides: overrides })
    * def startedRun = finished.startedId
    # the platform's plain read, as the console has always read it
    Given path jobsPath, job.jobId, 'runs', startedRun
    When method get
    Then status 200
    And match response.config.javaOptions contains secretOption
    # the tool's read
    * def got = callTool({ domain: domain, job_id: job.jobId, run_id: startedRun })
    * match got.structuredContent.config.envVars.MCP_KARATE_PASSWORD == '******'
    * match got.structuredContent.config.sparkConf['spark.mcp.karate.password'] == '******'
    * def maskedOptions = got.structuredContent.config.javaOptions.split(' ')
    * match maskedOptions contains '-Dmcp.karate.password=******'
    # the secret is nowhere in what the tool returned, in any field
    * def everything = JSON.stringify(got.result)
    * match everything !contains secret

  Scenario: an unknown run is the platform's own not-found error, passed through
    * def job = createJob('c')
    * def unknownRun = java.util.UUID.randomUUID().toString()
    * def failed = callTool({ domain: domain, job_id: job.jobId, run_id: unknownRun }, true)
    * match failed.result.isError == true
    * match failed.structuredContent.code == 'error.not_found'
    # the platform's wording is not pinned, only that its message names the run asked for
    * match failed.structuredContent.message contains unknownRun
