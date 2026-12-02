using System.Net;
using System.Net.Sockets;

namespace CampusNet
{
    public static class SourceAddressBinding
    {
        public static BindIPEndPoint Create(IPAddress sourceAddress)
        {
            return delegate(ServicePoint servicePoint, IPEndPoint remote, int retryCount)
            {
                // Returning null would let the operating system choose a different source address.
                if (remote.AddressFamily != AddressFamily.InterNetwork || retryCount != 0)
                {
                    throw new SocketException((int)SocketError.AddressNotAvailable);
                }

                return new IPEndPoint(sourceAddress, 0);
            };
        }
    }
}
