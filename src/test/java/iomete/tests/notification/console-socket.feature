@lock=api
Feature: Console socket, the live-update channel accepts a signed-in user

  Scenario: a signed-in user joins the live-update namespace in the run's domain
    The console gets live compute status over socket.io from the relay, which checks the
    user's token and domain when the browser joins. A rejected join leaves the console
    without live updates while every REST call still works, so nothing else here catches it.

    * def SocketIoClient = Java.type('iomete.helpers.socket.SocketIoClient')
    * def reply = SocketIoClient.join(baseUrl, '/socket.io/v2', token, domain)
    * match reply == '#regex 40/socket\\.io/v2,\\{"sid":.*'
