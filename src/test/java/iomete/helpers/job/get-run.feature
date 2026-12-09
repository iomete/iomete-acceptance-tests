@ignore
Feature: Read one job run without asserting on it (plumbing).
  Called by run-job.feature on every poll:
    karate.call('classpath:iomete/helpers/job/get-run.feature', { domain: d, jobsPath: p, jobId: id, runId: id })
  Returns status (the HTTP status) and run (the body on a 200, else null). It never fails on a status.

  Scenario: read the run
    Given url baseUrl
    And path jobsPath, jobId, 'runs', runId
    When method get
    * def status = responseStatus
    * def run = responseStatus == 200 ? response : null
