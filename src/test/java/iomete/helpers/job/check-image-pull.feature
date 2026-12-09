@ignore
Feature: Look for permanent image pull failures in a job run's events (plumbing).
  Called by run-job.feature while a run waits for its driver, so a run whose image cannot be
  pulled fails early instead of waiting out every poll:
    karate.call('classpath:iomete/helpers/job/check-image-pull.feature', { domain: d, jobId: id, runId: id })
  Returns pullFailure, the event note that best names the failure, or null. It never fails on a status.

  Scenario: read the run's events
    Given url baseUrl
    And path 'api/v2/domains/' + domain + '/spark/jobs', jobId, 'runs', runId, 'events'
    When method get
    * def events = responseStatus == 200 && Array.isArray(response) ? response : []
    * def allNotes = events.map(e => '' + (e.note || ''))
    # only permanent reasons count; a throttled or timed-out pull may still recover after the grace
    * def notes = allNotes.filter(n => /InvalidImageName|Failed to pull image.*(not found|manifest unknown|unauthorized|denied)/i.test(n))
    # a pull that failed once and then worked leaves its failure events behind, so a success clears them
    * def pulled = allNotes.some(n => /Successfully pulled image|already present on machine|Started container/.test(n))
    * def pullFailure = pulled ? null : notes.find(n => n.indexOf('Failed to pull image') >= 0) || (notes.length ? notes[notes.length - 1] : null)
