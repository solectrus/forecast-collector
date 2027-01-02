require 'net/http'
require 'user_agent'

# Base class for all forecast adapters.
# Provides common functionality for fetching and accumulating forecast data
# from different weather/solar forecast services.
#
# Subclasses must implement:
# - #fetch(index) - fetches and parses data for a configuration
# - #required_requests_count - returns number of API requests needed
# - #formatted_url(index) - returns complete API URL for a configuration
class BaseAdapter
  def initialize(config:)
    @config = config
  end

  attr_reader :config

  def fetch_data
    hashes = []
    requests_count = required_requests_count

    (0...requests_count).each do |index|
      print "  #{index}: #{url(index)} ... "
      begin
        hashes.append(fetch(index))
        puts 'OK'
      rescue StandardError => e
        puts "Error #{e}"
      end
    end

    accumulate(hashes)
  end

  def accumulate(hashes)
    valid_hashes = hashes.compact
    return if valid_hashes.empty?

    result = valid_hashes[0]
    valid_hashes[1..].each do |hash|
      hash.each { |timestamp, value| accumulate_value(result, timestamp, value) }
    end
    result
  end

  private

  def accumulate_value(result, timestamp, value)
    if value.is_a?(Hash)
      accumulate_hash_value(result, timestamp, value)
    else
      accumulate_scalar_value(result, timestamp, value)
    end
  end

  def accumulate_hash_value(result, timestamp, value)
    result[timestamp] ||= {}
    value.each do |field, field_value|
      if field.to_s.include?('watt')
        # watt or watt_clearsky - sum the values
        result[timestamp][field] ||= 0
        result[timestamp][field] += field_value
      else
        # Temperature, weather_code, etc. - keep the first value
        result[timestamp][field] ||= field_value
      end
    end
  end

  def accumulate_scalar_value(result, timestamp, value)
    result[timestamp] ||= 0
    result[timestamp] += value
  end

  public

  def url(index)
    URI.parse(formatted_url(index))
  end

  # Fetches forecast data for the given configuration index.
  # Must return a Hash with timestamp keys (Integer) and power values (Integer).
  # Format: { timestamp => watts, ... }
  # Example: { 1715011200 => 541, 1715013000 => 555 }
  def fetch(index)
    http_response = make_http_request(index)
    parsed_data = parse_json_response(http_response)
    parse_forecast_data(parsed_data)
  end

  # Step 1: Makes the HTTP request and returns the raw response
  # Can be overridden by subclasses for custom HTTP handling (e.g., authentication)
  def make_http_request(index)
    uri = url(index)

    Net::HTTP.start(uri.hostname, uri.port, use_ssl: uri.scheme == 'https') do |http|
      http.request(Net::HTTP::Get.new(uri, request_headers))
    end
  end

  # Headers sent with every request.
  # Can be overridden by subclasses that add their own, e.g. an API key.
  def request_headers
    { 'User-Agent' => UserAgent.current }
  end

  # Step 2: Parses the JSON response from HTTP response
  # Can be overridden by subclasses for custom parsing (e.g., XML, non-JSON APIs)
  def parse_json_response(http_response)
    case http_response
    when Net::HTTPOK
      JSON.parse(http_response.body)
    else
      # Raise a clear, self-contained error. It is caught and logged per request
      # in #fetch_data, so a failing request never aborts the collector loop.
      raise ["HTTP #{http_response.code} #{http_response.message}", error_detail(http_response)].compact.join(' - ')
    end
  end

  # Returns the reason the provider gives for a failed request, nil if unknown.
  # Can be overridden by subclasses whose API explains errors in the body.
  def error_detail(_http_response) = nil

  # Step 3: Extracts forecast data from parsed response into standard format.
  # Must be implemented by subclasses to handle their specific response structure.
  def parse_forecast_data(response_data)
    raise NotImplementedError, 'Subclass must implement #parse_forecast_data'
  end

  # Returns the display name of the provider
  # Can be overridden by subclasses for custom names
  def provider_name
    self.class.name.sub('Adapter', '')
  end

  # Returns the next fetch time as a Time object
  # Can be overridden by subclasses for custom scheduling
  def next_fetch_time
    Time.now + config.forecast_interval
  end

  # Returns the time of the first fetch after the start.
  # Can be overridden by subclasses that remember their schedule, so a restart
  # does not repeat a request the provider already answered.
  def first_fetch_time
    Time.now
  end

  # Returns the seconds before now that a fetch may still write.
  # Can be overridden by subclasses whose recent past values are observations,
  # not forecasts. Every other provider writes the future only.
  def lookback = 0

  # Returns human-readable pull schedule for startup logging.
  # Can be overridden by subclasses with custom scheduling.
  def pull_interval_message
    "every #{config.forecast_interval} seconds"
  end

  private

  # Returns the number of API requests needed for this adapter.
  # Used to determine how many API calls to make.
  # Must return an Integer.
  def required_requests_count
    raise NotImplementedError, 'Subclass must implement #required_requests_count'
  end

  # Returns the complete URL for the API call for the given configuration index.
  # Should include all necessary parameters (API key, coordinates, etc.).
  # Must return a String.
  # Example: "https://api.example.com/forecast?lat=51.13&lon=10.42&api_key=abc123"
  def formatted_url(index)
    raise NotImplementedError, 'Subclass must implement #formatted_url'
  end
end
