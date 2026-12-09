// A default port spelled out, a different host case or a trailing slash is still the same endpoint.
function(first, second) {
  var key = function(url) {
    var uri = java.net.URI.create(url).normalize();
    var scheme = String(uri.getScheme()).toLowerCase();
    var port = uri.getPort() != -1 ? uri.getPort() : (scheme == 'https' ? 443 : 80);
    var path = String(uri.getPath() || '').replace(/\/+$/, '');
    return scheme + '://' + String(uri.getHost()).toLowerCase() + ':' + port + path;
  };
  return key(first) == key(second);
}
