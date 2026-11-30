require 'json'
require 'tmpdir'
require 'rbconfig'
require 'uri'

Dir.mktmpdir('matveev-routing') do |dir|
  sub, rules, config = %w[sub rules config].map { |name| File.join(dir, name) }
  File.write(sub, "vless://11111111-1111-1111-1111-111111111111@example.com:443?security=tls#Test\n")
  builder = File.expand_path('../Resources/payload/tools/build-config.rb', __dir__)
  File.write(rules, '{}')
  File.write(sub, '')
  File.write(config + '.xray.json', 'stale')
  raise 'unconfigured component generation failed' unless system(RbConfig.ruby, builder, sub, config, '0', rules)
  provisioned = JSON.parse(File.read(config))
  raise 'unconfigured component must not capture traffic or change DNS' unless provisioned['inbounds'] == [] && !provisioned.key?('dns') && !provisioned.key?('route')
  raise 'unconfigured component retained a transport' unless provisioned['outbounds'] == [{'type' => 'direct', 'tag' => 'direct'}] && !File.exist?(config + '.xray.json')
  raise 'unconfigured file is not private' unless File.stat(config).mode & 0o777 == 0o600
  raise 'an empty subscription unexpectedly selected a node' if system(RbConfig.ruby, builder, sub, config, '1', rules, out: File::NULL, err: File::NULL)
  File.write(sub, "vless://11111111-1111-1111-1111-111111111111@example.com:443?security=tls#Test\n")
  raise 'provisioning ignored an existing subscription' if system(RbConfig.ruby, builder, sub, config, '0', rules, out: File::NULL, err: File::NULL)
  %w[selective all].each do |mode|
    # Legacy application fields must be ignored, including invalid path expressions.
    File.write(rules, JSON.generate({domains: ['*.example.com'], applications: ['Example'], processPathRegexes: ['['], mode: mode, automaticRoutingEnabled: false, adBlockingEnabled: false}))
    raise 'generation failed' unless system(RbConfig.ruby, builder, sub, config, '1', rules)
    value = JSON.parse(File.read(config))
    raise 'wrong final' unless value['route']['final'] == (mode == 'all' ? 'vpn' : 'direct')
    raise 'wrong DNS final' unless value['dns']['final'] == (mode == 'all' ? 'dns-vpn' : 'dns-direct')
    direct_dns = value['dns']['servers'].find { |server| server['tag'] == 'dns-direct' }
    raise 'direct DNS must use HTTPS with a numeric address outside the overridden system resolver' unless direct_dns && direct_dns['type'] == 'https' && direct_dns['server'] == '8.8.8.8' && direct_dns['server_port'] == 443 && direct_dns['detour'] == 'direct'
    backup_dns = value['dns']['servers'].find { |server| server['tag'] == 'dns-direct-backup' }
    raise 'backup DNS must use direct HTTPS with the correct TLS server name' unless backup_dns && backup_dns.values_at('type', 'server', 'server_port', 'detour') == ['https', '1.1.1.1', 443, 'direct'] && backup_dns.dig('tls', 'server_name') == 'cloudflare-dns.com'
    dns_rules = value['dns']['rules']
    direct_probe = dns_rules.select { |rule| rule['domain'] == ['api64.ipify.org'] }
    raise 'direct health check must try both upstreams without using the cache' unless direct_probe.map { |rule| rule.values_at('action', 'server', 'disable_cache') } == [['evaluate', 'dns-direct', true], ['route', 'dns-direct-backup', true]]
    final_direct = dns_rules.select { |rule| rule['server'] == 'dns-direct-backup' && !rule.key?('domain') }
    raise 'direct backup must only apply to ordinary DNS in selective mode' unless final_direct.size == (mode == 'selective' ? 1 : 0)
    raise 'direct DNS should preserve authoritative negative replies' unless dns_rules.any? { |rule| rule.values_at('match_response', 'response_rcode', 'action') == [true, 'NXDOMAIN', 'respond'] }
    raise 'recursive local DNS bootstrap was reintroduced' if value['dns']['servers'].any? { |server| server['type'] == 'local' }
    raise 'VPN server must use the independent direct HTTPS resolver' unless value['outbounds'][0]['domain_resolver']['server'] == 'dns-direct'
    raise 'obsolete duplicate bootstrap resolver was retained' if value['dns']['servers'].any? { |server| server['tag'] == 'dns-bootstrap' }
    raise 'IPv6 TUN regression was reintroduced' if value['inbounds'][0]['address'].any? { |a| a.include?(':') }
    raise 'private routes must bypass TUN' unless value['inbounds'][0]['route_exclude_address'] == ['10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16']
    raise 'DNS should prefer IPv4 without returning NXDOMAIN for IPv6 queries' unless value['dns']['strategy'] == 'prefer_ipv4'
    raise 'native TUN DNS hijacking is missing' unless value['inbounds'][0]['dns_mode'] == 'hijack'
    raise 'system DNS and TUN resolver addresses differ' unless value['inbounds'][0]['dns_address'] == ['198.18.0.2']
    route = value['route']['rules']
    raise 'wildcard not normalized' unless route.any? { |r| r['domain_suffix'] == ['example.com'] }
    resolver = mode == 'all' ? route.find { |r| r['domain_regex'] == ['.+'] && r['action'] == 'resolve' } : route.find { |r| r['domain_suffix'] == ['example.com'] && r['action'] == 'resolve' }
    raise 'routed destinations are not re-resolved through VPN DNS' unless resolver && resolver['server'] == 'dns-vpn' && resolver['strategy'] == 'prefer_ipv4'
    raise 'destination is routed before secure re-resolution' unless route.index(resolver) < route.index { |r| r['domain_suffix'] == ['example.com'] && r['outbound'] == 'vpn' }
    raise 'VPN diagnostic endpoint does not use VPN' unless route.any? { |r| r['domain'] == ['api4.ipify.org'] && r['outbound'] == 'vpn' }
    raise 'direct diagnostic endpoint does not bypass VPN' unless route.any? { |r| r['domain'] == ['api64.ipify.org'] && r['outbound'] == 'direct' }
    %w[api4.ipify.org api64.ipify.org].each do |domain|
      health_rule = value['dns']['rules'].find { |rule| rule['domain'] == [domain] }
      raise 'health checks can return stale cached DNS readiness' unless health_rule && health_rule['disable_cache'] == true
    end
    raise 'diagnostic DNS does not use VPN' unless value['dns']['rules'].any? { |r| r['domain'] == ['api4.ipify.org'] && r['server'] == 'dns-vpn' }
    raise 'DNS intercepted after custom domain route' unless route.index { |r| r['action'] == 'hijack-dns' } < route.index { |r| r['domain_suffix'] == ['example.com'] }
    raise 'legacy application DNS rule retained' if value['dns']['rules'].any? { |r| r.key?('process_name') || r.key?('process_path_regex') }
    raise 'legacy application route retained' if route.any? { |r| r.key?('process_path_regex') || (r.key?('process_name') && r['process_name'] != ['sing-box', 'xray']) }
    raise 'VPN engine loop prevention is missing' unless route.any? { |r| r['process_name'] == ['sing-box', 'xray'] && r['outbound'] == 'direct' }
  end
  ['api.*.example.com', 'https://example.com/a', '*example.com', 'foo..com'].each do |domain|
    File.write(rules, JSON.generate({domains: [domain]}))
    raise "invalid domain accepted: #{domain}" if system(RbConfig.ruby, builder, sub, config, '1', rules, out: File::NULL, err: File::NULL)
  end

  File.write(rules, '{}')
  raise 'default preset generation failed' unless system(RbConfig.ruby, builder, sub, config, '1', rules)
  sets = JSON.parse(File.read(config)).fetch('route').fetch('rule_set')
  seeds = File.expand_path('../Resources/payload/presets', __dir__)
  expected = sets.map { |rule| "#{rule.fetch('tag')}.srs" }
  raise 'bundled presets do not cover the default catalog' unless Dir.children(seeds).grep(/\.srs$/).sort == expected.sort
  sets.each do |rule|
    path = "/Library/Application Support/matveevVpn/bin/presets/#{rule.fetch('tag')}.srs"
    raise "missing startup path for #{rule.fetch('tag')}" unless rule['initial_path'] == path
  end

  preset_services = %w[youtube telegram discord]
  File.write(File.join(dir, 'ad-block-domains.txt'), "videoroll.net\nadnxs.com\n")
  File.write(rules, JSON.generate({domains: [], mode: 'selective', automaticRoutingEnabled: true, automaticServices: preset_services, adBlockingEnabled: true}))
  raise 'preset generation failed' unless system(RbConfig.ruby, builder, sub, config, '1', rules)
  generated_presets = JSON.parse(File.read(config))
  raise 'legacy DNS rule strategy is incompatible with response matching' if generated_presets.dig('dns', 'rules').any? { |rule| rule.key?('strategy') }
  raise 'preset refresh events must be visible to the controller' unless generated_presets.dig('log', 'level') == 'info'
  rule_sets = generated_presets.fetch('route').fetch('rule_set')
  tags = rule_sets.map { |rule| rule.fetch('tag') }
  expected_tags = %w[preset-youtube preset-telegram preset-discord preset-telegram-ip ad-block]
  raise 'selected preset rule sets are missing' unless expected_tags.all? { |tag| tags.include?(tag) }
  raise 'unselected presets were generated' if tags.include?('preset-openai')
  youtube_set = rule_sets.find { |rule| rule['tag'] == 'preset-youtube' }
  raise 'preset source is incorrect' unless youtube_set['url'].end_with?('/MetaCubeX/meta-rules-dat/sing/geo/geosite/youtube.srs') && youtube_set['update_interval'] == '1d'
  raise 'rule downloads must use the VPN' unless generated_presets.fetch('http_clients') == [{'tag' => 'rules-download', 'detour' => 'vpn'}]
  raise 'remote rule cache is missing' unless generated_presets.dig('experimental', 'cache_file', 'enabled') == true
  raise 'preset DNS must use VPN DNS' unless generated_presets.fetch('dns').fetch('rules').any? { |rule| rule['rule_set'] == preset_services.map { |service| "preset-#{service}" } && rule['server'] == 'dns-vpn' }
  expected_ad_domains = %w[videoroll.net adnxs.com]
  ad_rule_set = rule_sets.find { |rule| rule['tag'] == 'ad-block' }
  raise 'HaGeZi inline rule set is missing' unless ad_rule_set && ad_rule_set['type'] == 'inline' && ad_rule_set.dig('rules', 0, 'domain_suffix') == expected_ad_domains
  raise 'HaGeZi domains are missing from DNS blocking' unless generated_presets.fetch('dns').fetch('rules').any? { |rule| rule['rule_set'] == ['ad-block'] && rule['action'] == 'reject' }
  raise 'HaGeZi domains are missing from route blocking' unless generated_presets.fetch('route').fetch('rules').any? { |rule| rule['rule_set'] == ['ad-block'] && rule['action'] == 'reject' }
  raise 'HaGeZi updates are not routed through VPN DNS' unless generated_presets.fetch('dns').fetch('rules').any? { |rule| rule['domain'] == ['raw.githubusercontent.com'] && rule['server'] == 'dns-vpn' }
  raise 'HaGeZi updates are not routed through VPN' unless generated_presets.fetch('route').fetch('rules').any? { |rule| rule['domain'] == ['raw.githubusercontent.com'] && rule['outbound'] == 'vpn' }
  raise 'presets are not routed through VPN' unless generated_presets.fetch('route').fetch('rules').any? { |rule| expected_tags[0...4].all? { |tag| rule.fetch('rule_set', []).include?(tag) } && rule['outbound'] == 'vpn' }

  File.write(rules, JSON.generate({mode: 'selective', automaticRoutingEnabled: false, automaticServices: preset_services, adBlockingEnabled: false}))
  raise 'disabled preset generation failed' unless system(RbConfig.ruby, builder, sub, config, '1', rules)
  raise 'disabled presets still generated remote rules' if JSON.parse(File.read(config)).fetch('route').key?('rule_set')
  raise 'configs without remote presets must keep warning-level logging' unless JSON.parse(File.read(config)).dig('log', 'level') == 'warn'
  File.write(rules, JSON.generate({mode: 'all', automaticRoutingEnabled: true, automaticServices: preset_services, adBlockingEnabled: false}))
  raise 'all traffic generation failed' unless system(RbConfig.ruby, builder, sub, config, '1', rules)
  raise 'all traffic mode should not download service presets' if JSON.parse(File.read(config)).fetch('route').key?('rule_set')
  File.write(rules, JSON.generate({automaticServices: ['unsupported-service']}))
  raise 'unknown service preset accepted' if system(RbConfig.ruby, builder, sub, config, '1', rules, out: File::NULL, err: File::NULL)
  raise 'rules argument unexpectedly remained optional' if system(RbConfig.ruby, builder, sub, config, '1', out: File::NULL, err: File::NULL)

  File.write(rules, JSON.generate({domains: ['example.com'], mode: 'selective', automaticRoutingEnabled: false, adBlockingEnabled: false}))
  reality_key = 'A' * 43
  File.write(sub, "vless://11111111-1111-1111-1111-111111111111@reality.example.com:443?type=raw&security=reality&encryption=none&flow=xtls-rprx-vision&fp=chrome&sni=cover.example.com&pbk=#{reality_key}&sid=0123456789abcdef&spx=%2Fmodern#Reality\n")
  raise 'REALITY generation failed' unless system(RbConfig.ruby, builder, sub, config, '1', rules)
  reality_main = JSON.parse(File.read(config))
  reality_sidecar = JSON.parse(File.read(config + '.xray.json'))
  vpn = reality_main.fetch('outbounds').find { |outbound| outbound['tag'] == 'vpn' }
  raise 'REALITY must use the private Xray transport' unless vpn == {'type' => 'socks', 'tag' => 'vpn', 'server' => '127.0.0.1', 'server_port' => 18_443, 'version' => '5'}
  raise 'Xray loop prevention is missing' unless reality_main.fetch('route').fetch('rules').any? { |rule| rule['process_name']&.include?('xray') && rule['outbound'] == 'direct' }
  raise 'Xray uplink must dial IPv4' unless reality_sidecar.fetch('outbounds').first.fetch('settings')['domainStrategy'] == 'UseIPv4'
  stream = reality_sidecar.fetch('outbounds').first.fetch('streamSettings')
  settings = stream.fetch('realitySettings')
  raise 'modern raw transport was not preserved' unless stream['network'] == 'raw'
  raise 'REALITY parameters were not preserved' unless settings['serverName'] == 'cover.example.com' && settings['password'] == reality_key && settings['shortId'] == '0123456789abcdef' && settings['spiderX'] == '/modern'
  marker = reality_main.fetch('route').fetch('rules').first.fetch('process_name').first
  raise 'sidecar transaction marker is missing' unless marker.start_with?('matveev-xray-config-')

  raise 'native REALITY generation failed' unless system(RbConfig.ruby, builder, sub, config, '1', rules, '--sing-box-reality')
  native = JSON.parse(File.read(config)).fetch('outbounds').find { |outbound| outbound['tag'] == 'vpn' }
  raise 'native REALITY still uses Xray' if File.exist?(config + '.xray.json') || native['type'] != 'vless'
  raise 'native REALITY changed the server or VLESS flow' unless native.values_at('server', 'server_port', 'flow') == ['reality.example.com', 443, 'xtls-rprx-vision']
  expected_tls = {'enabled' => true, 'server_name' => 'cover.example.com',
                  'utls' => {'enabled' => true, 'fingerprint' => 'chrome'},
                  'reality' => {'enabled' => true, 'public_key' => reality_key, 'short_id' => '0123456789abcdef'}}
  raise 'native REALITY lost handshake fields' unless native['tls'] == expected_tls

  xhttp_extra = {xPaddingBytes: '100-1000', noGRPCHeader: false}
  File.write(sub, "vless://11111111-1111-1111-1111-111111111111@xhttp.example.com:443?type=xhttp&security=reality&encryption=none&flow=xtls-rprx-vision&fp=chrome&sni=cover.example.com&pbk=#{reality_key}&sid=0123456789abcdef&path=%2Fhidden&host=cdn.example.com&mode=stream-up&extra=#{URI.encode_www_form_component(JSON.generate(xhttp_extra))}#XHTTP-Reality\n")
  raise 'XHTTP accepted by native REALITY mode' if system(RbConfig.ruby, builder, sub, config, '1', rules, '--sing-box-reality', out: File::NULL, err: File::NULL)
  raise 'XHTTP REALITY generation failed' unless system(RbConfig.ruby, builder, sub, config, '1', rules)
  xhttp_reality = JSON.parse(File.read(config + '.xray.json')).fetch('outbounds').first.fetch('streamSettings')
  raise 'XHTTP transport was not generated' unless xhttp_reality['network'] == 'xhttp'
  raise 'XHTTP settings were not preserved' unless xhttp_reality['xhttpSettings'] == {'host' => 'cdn.example.com', 'path' => '/hidden', 'mode' => 'stream-up', 'extra' => {'xPaddingBytes' => '100-1000', 'noGRPCHeader' => false}}
  raise 'XHTTP REALITY security was lost' unless xhttp_reality['security'] == 'reality' && xhttp_reality['realitySettings']['password'] == reality_key

  File.write(sub, "vless://11111111-1111-1111-1111-111111111111@tls.example.com:443?type=splithttp&security=tls&encryption=none&fp=chrome&sni=edge.example.com&alpn=h2%2Chttp%2F1.1&path=%2Fx&host=edge.example.com&mode=auto#XHTTP-TLS\n")
  raise 'XHTTP TLS generation failed' unless system(RbConfig.ruby, builder, sub, config, '1', rules)
  xhttp_tls = JSON.parse(File.read(config + '.xray.json')).fetch('outbounds').first.fetch('streamSettings')
  raise 'SplitHTTP alias was not normalized' unless xhttp_tls['network'] == 'xhttp'
  raise 'XHTTP TLS settings were not preserved' unless xhttp_tls['tlsSettings'] == {'serverName' => 'edge.example.com', 'fingerprint' => 'chrome', 'alpn' => ['h2', 'http/1.1']}

  File.write(sub, "vless://11111111-1111-1111-1111-111111111111@tls.example.com:443?type=xhttp&security=tls&encryption=none&host=bad.example.com%2Fcrash#Invalid-XHTTP\n")
  raise 'unsafe XHTTP host was accepted' if system(RbConfig.ruby, builder, sub, config, '1', rules, out: File::NULL, err: File::NULL)

  File.write(sub, "vless://11111111-1111-1111-1111-111111111111@example.com:443?type=raw&security=tls&fp=chrome&alpn=h2%2Chttp%2F1.1#Raw-TLS\n")
  raise 'raw TLS generation failed' unless system(RbConfig.ruby, builder, sub, config, '1', rules)
  raw_tls = JSON.parse(File.read(config)).fetch('outbounds').first
  raise 'raw alias created a redundant transport' if raw_tls.key?('transport')
  raise 'raw TLS ALPN was not preserved' unless raw_tls.fetch('tls')['alpn'] == ['h2', 'http/1.1']
  raise 'stale Xray sidecar was retained' if File.exist?(config + '.xray.json')

  File.write(sub, "vless://11111111-1111-1111-1111-111111111111@example.com:443?type=ws&security=tls&path=%2Fsocket&alpn=http%2F1.1#WebSocket-TLS\n")
  raise 'WebSocket TLS generation failed' unless system(RbConfig.ruby, builder, sub, config, '1', rules)
  ws_tls = JSON.parse(File.read(config)).fetch('outbounds').first
  raise 'TLS ALPN was not applied to WebSocket' unless ws_tls.fetch('transport')['type'] == 'ws' && ws_tls.fetch('tls')['alpn'] == ['http/1.1']

  pin = Array.new(32, 'ab').join(':')
  File.write(sub, "hy2://user%3Apass+word@[2001:db8::1]/?pinSHA256=#{pin}&sni=cover.example.com&insecure=1&obfs=salamander&obfs-password=test%2Bkey#Canada\n")
  File.write(config + '.xray.json', 'stale')
  raise 'Hysteria 2 generation failed' unless system(RbConfig.ruby, builder, sub, config, '1', rules)
  hy2 = JSON.parse(File.read(config)).fetch('outbounds').first
  raise 'Hysteria 2 endpoint or credential changed' unless hy2.values_at('type', 'server', 'server_port', 'password') == ['hysteria2', '2001:db8::1', 443, 'user:pass+word']
  raise 'Hysteria 2 obfuscation parameters changed' unless hy2['obfs'] == {'type' => 'salamander', 'password' => 'test+key'}
  expected_pin = [['ab' * 32].pack('H*')].pack('m0')
  expected_tls = {'enabled' => true, 'server_name' => 'cover.example.com', 'certificate_sha256' => [expected_pin]}
  raise 'Hysteria 2 must pin the whole leaf certificate' unless hy2['tls'] == expected_tls
  raise 'stale Xray sidecar was retained for Hysteria 2' if File.exist?(config + '.xray.json')
  File.write(sub, "hysteria2://password@vpn.example.com:27017?pinSHA256=typo&insecure=1\n")
  raise 'invalid Hysteria 2 pin was accepted' if system(RbConfig.ruby, builder, sub, config, '1', rules, out: File::NULL, err: File::NULL)
  File.write(sub, "hysteria2://password@vpn.example.com:27017\n")
  raise 'Hysteria 2 with standard TLS generation failed' unless system(RbConfig.ruby, builder, sub, config, '1', rules)
  raise 'Hysteria 2 should verify TLS by default' unless JSON.parse(File.read(config)).dig('outbounds', 0, 'tls') == {'enabled' => true, 'server_name' => 'vpn.example.com'}
end
puts 'routing: domains, legacy application fields, presets, ad blocking, modes, secure DNS, VLESS and Hysteria 2 transports passed'
