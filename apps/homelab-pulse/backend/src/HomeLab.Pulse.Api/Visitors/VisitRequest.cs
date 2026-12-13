namespace HomeLab.Pulse.Api.Visitors;

// The browser's report of a page load. Owner is set by a browser the owner marked as theirs; anyone can
// send it, and all it does is hide the sender's own address.
public sealed record VisitRequest(bool Owner);
