# InfoDash

The concept is for a server application and client applications that will collect a variety of information and present it to me. This is a personal application, not meant (at least initially) for a wide audience.

## Design Priorities

- Performance. The server application will run on a RaspberryPi or similar.
- Be a good citizen. Don't misbehave when calling external APIs by calling them too frequently.
- Clear, well-factored code. The code should be modular and human-readable. Favor expressiveness over conciseness.
- Use liberal inline comments to explain the "why" rather than the "what" when doing anything suprising, kludgy, or hacky. Ensure that comments stay in sync with code.
- Keep a running log of design decisions.

## Project Phases

- PHASE 1: A Ruby server application that:
  - Fetches data from various sources
  - Provides a restful API that can be accessed by TUI or Javascript clients
- PHASE 2: A Ruby TUI that queries the server and displays this information
- PHASE 3: A React application that queries the server application

## PHASE 1 Goals

A Ruby application that collects information from various sources.

Some sources may best be represented in a timeseries-like database, others not.

Some information sources will be fetched by the Ruby application, such as RSS feeds.

Other information sources will be written to the Ruby application by other locally running applications such as small applications running on RP2350 or similar embedded controllers.

Some sources will be analyzed by AI via Amazon Bedrock, another AI API service, or (ideally) tiny models running locally on the RPi itself.

Some sources may involve fetches that MUTATE existing data. For example, a list of Gmail messages may be mutated by subsequent fetches.

Other fetches should be idempotent. i.e. subsequent calls to an RSS feed should not duplicate items. We'll need to store some sort of external unique ID for these items

Example datasources:

- RSS feeds
  - Local weather and weather in other cities
  - Sports scores
  - News
- Incoming data from local IoT devices
  - Temperature sensors
  - Misc data such as the names of devices on the local LAN
  - ???
- Reddit
  - List of threads in subscribed forums
  - AI summaries of recent messages and trends in my subscribed subreddits
  - Pending private messages and modmail
- Gmail messages
  - List of messages including read/unread state
  - AI will be used to summarize and highlight pending action items
- Server device data
  - Current RAM usage
  - Current CPU usage

Each datasource will have several config values such as retention policy and fetch frequency. If possible, some timeseries-like data should also be compressed/collapsed when past a certain age.

We should keep a record of each outgoing data fetch attempt and perform exponential backoff on failures.

Provide an API that allows client apps to performantly request data from multiple sources (could be 20+ sources)

This is a personal application but I may have several (less than 20) copies of the application

We'll need some kind of background worker process(es) to perform tasks like pruning old data and creating AI summaries

## PHASE 1 Questions

- What server? Rails, Sinatra, bespoke Ruby, or something else? Because we're running on a RPi or similar, Rails may be too heavy
- What database? Presumably sqlite, but open to other ideas. There could be multiple data stores.
- General app architecture. Some data sources may be extremely similar in functionality, e.g. various RSS feeds. Some may be bespoke one-offs. How to represent this?
- How to store configuration for this application, including per-user secrets. (For phase 1, config can be a manually edited file on the server)
- Design a server-side caching solution so that "eager" or misbehaving client apps won't incur a performance problem as their requests can be satisfied purely from RAM. Caching layer can be SolidCache, Redis, or whatever you feel is appropriate.
- Are there tiny local LLM models suitable for running on a RaspberryPi that can perform basic summarization tasks?
