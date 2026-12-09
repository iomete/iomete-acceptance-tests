@ignore
Feature: Start one run of a job and wait until it ends (plumbing).
  Returns the run as run, without asserting on its outcome, so the caller decides:
    def result = karate.call('classpath:iomete/helpers/job/run-job.feature', { jobId: id, waitCount: 96 })
  waitCount is the number of 10s polls before giving up (default 60). runResourceTags tags this
  run only ([{key, value}]). runJobApi: 'v2' goes through the V2 API the console uses, 'sdk'
  through the V2 SDK API (default v1). runOverrides is the run's body (arguments, envVars,
  sparkConf...; default none). Inputs carry a run prefix because karate.get also sees the
  caller's variables. A run whose driver cannot pull its image fails after 2 minutes of pull
  failures instead of waiting out every poll.

  Scenario: start a run and poll it until it reaches a terminal status
    * def runJobApi = karate.get('runJobApi', 'v1')
    * def jobsPath = runJobApi == 'sdk' ? 'api/v2/domains/' + domain + '/sdk/spark/jobs' : 'api/' + runJobApi + '/domains/' + domain + '/spark/jobs'
    * def waitCount = karate.get('waitCount', 60)
    * def runResourceTags = karate.get('runResourceTags', null)
    * def runRequest = karate.merge(karate.get('runOverrides', {}), runResourceTags ? { resourceTags: runResourceTags } : {})

    Given url baseUrl
    And path jobsPath, jobId, 'runs'
    And request runRequest
    When method post
    Then status 200
    * def startedId = response.id

    # poll every 10s until the run ends. A JS loop rather than `retry until`, so a run whose image
    # cannot be pulled fails once pull failures have lasted 2 minutes instead of using every poll.
    * def terminalStatuses = ['COMPLETED', 'FAILED', 'ABORTED', 'SUBMISSION_FAILED']
    * def pullGraceMs = 2 * 60 * 1000
    * def waitForRun =
      """
      function() {
        var last = null;
        var pullFailingSince = 0;
        for (var i = 1; i <= waitCount; i++) {
          // a PRIORITY run's row can lag the orchestrator queue, so a 404 means not yet
          var read = karate.call('classpath:iomete/helpers/job/get-run.feature', { domain: domain, jobsPath: jobsPath, jobId: jobId, runId: startedId });
          last = read.run ? read.run.driverStatus : 'HTTP ' + read.status;
          if (read.run && terminalStatuses.includes(read.run.driverStatus)) return { run: read.run };

          // a driver stuck on its image stays SUBMITTED; once it runs, an earlier pull failure no longer matters
          if (last == 'SUBMITTED' && i % 3 == 0) {
            var check = karate.call('classpath:iomete/helpers/job/check-image-pull.feature', { domain: domain, jobId: jobId, runId: startedId });
            if (!check.pullFailure) {
              pullFailingSince = 0;
            } else {
              if (!pullFailingSince) pullFailingSince = java.lang.System.currentTimeMillis();
              karate.log('run ' + startedId + ' cannot pull its image: ' + redact(check.pullFailure));
              if (java.lang.System.currentTimeMillis() - pullFailingSince >= pullGraceMs) {
                return { failure: 'run ' + startedId + ' of job ' + jobId + ' gave up after ' + (pullGraceMs / 60000) + ' min of image pull failures: ' + redact(check.pullFailure) };
              }
            }
          }

          java.lang.Thread.sleep(10000);
        }

        return { failure: 'run ' + startedId + ' of job ' + jobId + ' did not end after ' + waitCount + ' polls, last status ' + last };
      }
      """
    * def waited = waitForRun()
    * if (waited.failure) karate.fail(waited.failure)
    * def run = waited.run
